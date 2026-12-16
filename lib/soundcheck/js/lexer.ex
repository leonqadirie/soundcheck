defmodule Soundcheck.JS.Lexer do
  @moduledoc false
  # Keep byte offsets with an exclusive stop. Decode string escapes, but
  # treat template substitutions as dynamic. TypeScript annotations pass
  # through as ordinary tokens.
  #
  # A slash starts a regex unless the previous token can end an expression.
  # Scan unfinished literals and comments to end of input so partial files
  # still produce tokens. The scanners return the unconsumed rest, and a
  # token's offsets follow from the sizes of the input before and after it.

  @type offset :: non_neg_integer()

  @type token ::
          {:ident | :string | :punct, String.t(), offset(), offset()}
          | {:template, String.t() | :dynamic, offset(), offset()}
          | {:number | :regex, nil, offset(), offset()}

  # Match longer operators before their prefixes.
  @puncts ~w(... => === !== == != <= >= && || ?? ?. ++ --)

  # Keywords after which `/` starts a regex rather than dividing.
  @regex_after_keywords ~w(return typeof instanceof in of new delete void throw case do else yield await)

  # Brackets map to their closers; the lexer's consumers match on them.
  @pairs %{"(" => ")", "[" => "]", "{" => "}"}
  @closers Map.values(@pairs)

  defguardp is_ident_start(c) when c in ?a..?z or c in ?A..?Z or c in [?_, ?$]
  defguardp is_ident_char(c) when is_ident_start(c) or c in ?0..?9

  @spec tokenize(String.t()) :: [token()]
  def tokenize(source) when is_binary(source),
    do: source |> scan(byte_size(source), nil, []) |> Enum.reverse()

  defp scan("", _size, _prev, acc), do: acc

  defp scan(<<c, rest::binary>>, size, prev, acc) when c in [?\s, ?\t, ?\n, ?\r, ?\f, ?\v],
    do: scan(rest, size, prev, acc)

  defp scan("//" <> rest, size, prev, acc), do: scan(skip_past(rest, "\n"), size, prev, acc)
  defp scan("/*" <> rest, size, prev, acc), do: scan(skip_past(rest, "*/"), size, prev, acc)

  defp scan(<<quote, rest::binary>> = source, size, _prev, acc) when quote in [?", ?'] do
    {value, rest} = string(rest, quote, "")
    emit(:string, value, source, rest, size, acc)
  end

  defp scan("`" <> rest = source, size, _prev, acc) do
    {value, rest} = template(rest, "")
    emit(:template, value, source, rest, size, acc)
  end

  defp scan("/" <> rest = source, size, prev, acc) do
    if regex_allowed?(prev),
      do: emit(:regex, source, regex(rest, false), size, acc),
      else: emit(:punct, source, rest, size, acc)
  end

  defp scan(<<c, _::binary>> = source, size, _prev, acc) when is_ident_start(c),
    do: emit(:ident, source, skip_ident(source, false), size, acc)

  # Keep radix prefixes, exponents and BigInt suffixes with the number.
  defp scan(<<c, _::binary>> = source, size, _prev, acc) when c in ?0..?9,
    do: emit(:number, source, skip_ident(source, true), size, acc)

  for op <- @puncts do
    defp scan(unquote(op) <> rest = source, size, _prev, acc),
      do: emit(:punct, source, rest, size, acc)
  end

  defp scan(<<_::utf8, rest::binary>> = source, size, _prev, acc),
    do: emit(:punct, source, rest, size, acc)

  # A byte that is not valid UTF-8 becomes a one-byte token.
  defp scan(<<_, rest::binary>> = source, size, _prev, acc),
    do: emit(:punct, source, rest, size, acc)

  # Identifiers and punctuation carry their text; numbers and regexes none.
  defp emit(type, source, rest, size, acc) do
    text = binary_part(source, 0, byte_size(source) - byte_size(rest))
    emit(type, if(type in [:ident, :punct], do: text), source, rest, size, acc)
  end

  defp emit(type, value, source, rest, size, acc) do
    token = {type, value, size - byte_size(source), size - byte_size(rest)}
    scan(rest, size, token, [token | acc])
  end

  defp regex_allowed?(nil), do: true
  defp regex_allowed?({:ident, name, _, _}), do: name in @regex_after_keywords
  defp regex_allowed?({:punct, op, _, _}), do: op not in @closers
  defp regex_allowed?(_literal), do: false

  # The decoded value omits escape bytes and the closing quote. A newline
  # ends an unterminated string without being consumed.
  defp string(<<quote, rest::binary>>, quote, acc), do: {acc, rest}

  defp string(<<?\\, rest::binary>>, quote, acc) when rest != "" do
    {text, rest} = escape(rest)
    string(rest, quote, acc <> text)
  end

  defp string(<<c, rest::binary>>, quote, acc) when c != ?\n,
    do: string(rest, quote, <<acc::binary, c>>)

  defp string(rest, _quote, acc), do: {acc, rest}

  # Substitutions make the value dynamic. Still scan nested strings, braces
  # and templates to find the real closing backtick.
  defp template("`" <> rest, acc), do: {acc, rest}
  defp template("${" <> rest, _acc), do: template(substitution(rest, 0), :dynamic)

  defp template(<<?\\, rest::binary>>, acc) when rest != "" do
    {text, rest} = escape(rest)
    template(rest, append(acc, text))
  end

  defp template(<<c, rest::binary>>, acc), do: template(rest, append(acc, <<c>>))
  defp template("", acc), do: {acc, ""}

  defp append(:dynamic, _text), do: :dynamic
  defp append(acc, text), do: acc <> text

  # The text an escape sequence stands for, given the source after its
  # backslash, and the rest. A malformed hex or Unicode escape keeps its
  # letter, and a code point UTF-8 cannot hold becomes U+FFFD.
  defp escape(<<c, rest::binary>> = source) when c in [?x, ?u] do
    case Regex.run(~r/\A(?:x([[:xdigit:]]{2})|u([[:xdigit:]]{4})|u\{([[:xdigit:]]+)\})/, source) do
      [match | digits] ->
        unit = digits |> Enum.join() |> String.to_integer(16)

        code_point(
          unit,
          binary_part(source, byte_size(match), byte_size(source) - byte_size(match))
        )

      nil ->
        {<<c>>, rest}
    end
  end

  for {letter, char} <- [
        {?n, ?\n},
        {?t, ?\t},
        {?r, ?\r},
        {?b, ?\b},
        {?f, ?\f},
        {?v, ?\v},
        {?0, 0}
      ] do
    defp escape(<<unquote(letter), rest::binary>>), do: {<<unquote(char)>>, rest}
  end

  # A backslash before a line terminator continues the line.
  for terminator <- ["\r\n", "\n", "\r", "\u2028", "\u2029"] do
    defp escape(unquote(terminator) <> rest), do: {"", rest}
  end

  defp escape(<<c::utf8, rest::binary>>), do: {<<c::utf8>>, rest}
  defp escape(<<c, rest::binary>>), do: {<<c>>, rest}

  # Join a UTF-16 surrogate pair written as two `\u` escapes.
  defp code_point(high, "\\u" <> <<low::binary-size(4), rest::binary>> = source)
       when high in 0xD800..0xDBFF do
    case Integer.parse(low, 16) do
      {low, ""} when low in 0xDC00..0xDFFF ->
        {<<0x10000 + (high - 0xD800) * 0x400 + (low - 0xDC00)::utf8>>, rest}

      _ ->
        {"\uFFFD", source}
    end
  end

  defp code_point(unit, rest) when unit in 0xD800..0xDFFF or unit > 0x10FFFF, do: {"\uFFFD", rest}

  defp code_point(unit, rest), do: {<<unit::utf8>>, rest}

  # The rest after the `}` that closes a `${` substitution.
  defp substitution("}" <> rest, 0), do: rest
  defp substitution("}" <> rest, depth), do: substitution(rest, depth - 1)
  defp substitution("{" <> rest, depth), do: substitution(rest, depth + 1)

  defp substitution(<<quote, rest::binary>>, depth) when quote in [?", ?'],
    do: rest |> string(quote, "") |> elem(1) |> substitution(depth)

  defp substitution("`" <> rest, depth),
    do: rest |> template("") |> elem(1) |> substitution(depth)

  defp substitution(<<_, rest::binary>>, depth), do: substitution(rest, depth)
  defp substitution("", _depth), do: ""

  # A slash inside a character class cannot close a regex. The flags after
  # the closing slash belong to the regex.
  defp regex(<<?\\, _, rest::binary>>, class?), do: regex(rest, class?)
  defp regex("[" <> rest, _class?), do: regex(rest, true)
  defp regex("]" <> rest, _class?), do: regex(rest, false)
  defp regex("/" <> rest, false), do: skip_ident(rest, false)
  defp regex(<<c, rest::binary>>, class?) when c != ?\n, do: regex(rest, class?)
  defp regex(rest, _class?), do: rest

  defp skip_past(binary, pattern) do
    case :binary.split(binary, pattern) do
      [_skipped, rest] -> rest
      [_unterminated] -> ""
    end
  end

  defp skip_ident(<<?., rest::binary>>, true), do: skip_ident(rest, true)
  defp skip_ident(<<c, rest::binary>>, dot?) when is_ident_char(c), do: skip_ident(rest, dot?)

  defp skip_ident(rest, _dot?), do: rest

  @doc """
  Splits the bracketed list that `tokens` starts with into its top-level
  comma-separated items, and returns them with the closing token. An
  unmatched opener stands in for its own closer and yields no items.
  """
  @spec arguments([token()]) :: {[[token()]], token()}
  def arguments([open | _] = tokens) do
    case enclosed(tokens) do
      {:ok, inner, close, _rest} -> {split_commas(inner, [], []), close}
      :error -> {[], open}
    end
  end

  @doc """
  Returns the tokens between the bracket `tokens` starts with and its
  closer. Only the innermost open bracket can match; mismatched closers
  are ordinary tokens.
  """
  @spec enclosed([token()]) :: {:ok, [token()], token(), [token()]} | :error
  def enclosed([{:punct, open, _, _} | rest]) when is_map_key(@pairs, open),
    do: enclosed(rest, [@pairs[open]], [])

  defp enclosed([], _closers, _inner), do: :error

  defp enclosed([{:punct, c, _, _} = token | rest], [c], inner),
    do: {:ok, Enum.reverse(inner), token, rest}

  defp enclosed([{:punct, c, _, _} = token | rest], [c | closers], inner),
    do: enclosed(rest, closers, [token | inner])

  defp enclosed([{:punct, open, _, _} = token | rest], closers, inner)
       when is_map_key(@pairs, open),
       do: enclosed(rest, [@pairs[open] | closers], [token | inner])

  defp enclosed([token | rest], closers, inner), do: enclosed(rest, closers, [token | inner])

  # Split only at top-level commas. Preserve empty items between commas but
  # ignore a trailing comma.
  defp split_commas([], [], items), do: Enum.reverse(items)
  defp split_commas([], item, items), do: Enum.reverse([Enum.reverse(item) | items])

  defp split_commas([{:punct, ",", _, _} | rest], item, items),
    do: split_commas(rest, [], [Enum.reverse(item) | items])

  defp split_commas([{:punct, open, _, _} = token | rest] = tokens, item, items)
       when is_map_key(@pairs, open) do
    case enclosed(tokens) do
      {:ok, inner, close, rest} ->
        split_commas(rest, [close | Enum.reverse(inner, [token | item])], items)

      :error ->
        split_commas(rest, [token | item], items)
    end
  end

  defp split_commas([token | rest], item, items), do: split_commas(rest, [token | item], items)
end
