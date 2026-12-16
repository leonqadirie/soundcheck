defmodule Soundcheck.Heex.Lexer do
  @moduledoc false
  # Tokens use byte offsets with an inclusive start and exclusive stop. The
  # parser converts these to file positions. Keep separate bounds for names,
  # values and embedded code so findings can point inside a tag.
  #
  # Emit error tokens instead of raising so the parser can keep earlier
  # nodes.

  @whitespace [?\s, ?\t, ?\n, ?\r, ?\f]

  @raw_text_tags ["script", "style"]

  # `Phoenix.LiveView.HTMLEngine.void?/1` in LiveView 1.2.17. Its list
  # differs from the HTML spec, so the parser's void list does not apply.
  @void_tags ~w(area base br col hr img input link meta param command keygen source)
  @no_scope_tags @raw_text_tags ++ @void_tags

  defguardp is_whitespace(c) when c in @whitespace

  # LiveView's stop characters end a tag name. They are all ASCII, so a
  # byte scan keeps multibyte characters whole.
  defguardp is_name_char(c) when not is_whitespace(c) and c not in [?>, ?/, ?=, ?", ?']

  # LiveView's stop characters. `attrs/4` reads a leading `{` as a root
  # attribute before a name can start, so `{` and `<` only appear inside one.
  defguardp is_attr_name_char(c)
            when not is_whitespace(c) and c not in [?=, ?>, ?/, ?", ?']

  @type offset :: non_neg_integer()

  @type attr_value ::
          {:string, delimiter :: ?" | ?', offset(), offset()} | {:expr, offset(), offset()} | nil

  @type meta :: %{start: offset(), stop: offset()}
  @type code_meta :: %{
          start: offset(),
          stop: offset(),
          code_start: offset(),
          code_stop: offset()
        }

  @type attr ::
          {name :: String.t(), attr_value(),
           %{start: offset(), stop: offset(), name_start: offset(), name_stop: offset()}}
          | {:root, attr_value(), meta()}

  @type token ::
          {:text, meta()}
          | {:open, name :: String.t(), [attr()],
             %{start: offset(), stop: offset(), closing: :normal | :self}}
          | {:close, name :: String.t(), meta()}
          | {:body_expr, code_meta()}
          | {:eex, :expr | :start | :middle | :end, marker :: String.t(), code_meta()}
          | {:comment, :html | :eex, meta()}
          | {:error, message :: String.t(), meta()}

  @spec tokenize(String.t()) :: [token()]
  def tokenize(source) when is_binary(source) do
    source
    |> text(0, source, 0, [], nil)
    |> Enum.reverse()
  end

  # `no_curly` tracks depth inside `phx-no-curly-interpolation` and stays
  # nil outside it.

  defp text("", i, _src, text_start, acc, _no_curly), do: flush(acc, text_start, i)

  # LiveView keeps a doctype as text through the next `>`, in either case
  # but not mixed case.
  defp text(<<"<!", doctype::binary-size(7), _::binary>>, i, src, text_start, acc, no_curly)
       when doctype in ["doctype", "DOCTYPE"] do
    case find(src, ">", i + 9) do
      {:ok, at} -> text(rest_at(src, at + 1), at + 1, src, text_start, acc, no_curly)
      :error -> [error("unclosed `<!#{doctype}`", i, byte_size(src)) | flush(acc, text_start, i)]
    end
  end

  # Plain text skips the `token/4` dispatch, which only `<` and `{` can start.
  defp text(<<c, rest::binary>>, i, src, text_start, acc, no_curly) when c not in [?<, ?{],
    do: text(rest, i + 1, src, text_start, acc, no_curly)

  defp text(<<_, rest::binary>> = bin, i, src, text_start, acc, no_curly) do
    case token(bin, i, src, no_curly) do
      nil ->
        text(rest, i + 1, src, text_start, acc, no_curly)

      {tokens, next, no_curly} ->
        acc = tokens ++ flush(acc, text_start, i)
        text(rest_at(src, next), next, src, next, acc, no_curly)

      {:halt, tokens} ->
        tokens ++ flush(acc, text_start, i)
    end
  end

  # The reversed tokens that start at `i`, the offset after them and the
  # new `no_curly` depth. Nil means `i` holds plain text.
  # EEx turns `<%%` into `<%` before LiveView reads the HTML, and `%` can
  # start a tag name, so the name starts at the second `%`.
  defp token("<%%" <> _, i, src, no_curly) do
    {open, tokens, next} = open_tag(src, i, i + 2)
    {tokens, next, track_open(no_curly, open)}
  end

  defp token("<%" <> _, i, src, no_curly) do
    {token, next} = eex_tag(src, i)
    {[token], next, no_curly}
  end

  defp token("<!--" <> _, i, src, no_curly) do
    {tokens, next} = html_comment(src, i, i, i + 4, [])
    {tokens, next, no_curly}
  end

  defp token("</" <> _, i, src, no_curly) do
    {token, next} = close_tag(src, i)
    {[token], next, track_close(no_curly, token)}
  end

  # LiveView rejects a `<` that no name follows; keep it as text.
  defp token(<<?<, c, _::binary>>, i, src, no_curly) when is_name_char(c) do
    {open, tokens, next} = open_tag(src, i, i + 1)
    {tokens, next, track_open(no_curly, open)}
  end

  defp token("{" <> rest, i, src, nil) do
    case expr(rest, i + 1, 0) do
      {:ok, close} ->
        meta = %{start: i, stop: close + 1, code_start: i + 1, code_stop: close}
        {[{:body_expr, meta}], close + 1, nil}

      :error ->
        {:halt, [error("unclosed `{` expression", i, byte_size(src))]}
    end
  end

  defp token(_rest, _i, _src, _no_curly), do: nil

  defp flush(acc, start, stop) when stop > start, do: [{:text, %{start: start, stop: stop}} | acc]
  defp flush(acc, _start, _stop), do: acc

  defp delimited(src, start, content_start, terminator, kind, message) do
    case find(src, terminator, content_start) do
      {:ok, at} ->
        stop = at + byte_size(terminator)
        {{:comment, kind, %{start: start, stop: stop}}, stop}

      :error ->
        {error(message, start, byte_size(src)), byte_size(src)}
    end
  end

  # LiveView runs EEx before HTML, so EEx tags inside an HTML comment still
  # count, and the comment can end only outside them. Split the comment
  # into fragments around each EEx tag; `fragment` is where the current one
  # starts. Curly expressions stay inert.
  defp html_comment(src, open, fragment, from, acc) do
    case comment_stop(rest_at(src, from), from) do
      {:close, at} ->
        {[{:comment, :html, %{start: fragment, stop: at + 3}} | acc], at + 3}

      {:eex, at} ->
        if binary_part(src, at, min(3, byte_size(src) - at)) == "<%%" do
          html_comment(src, open, fragment, at + 3, acc)
        else
          {token, next} = eex_tag(src, at)
          acc = [token | comment_fragment(acc, fragment, at)]
          html_comment(src, open, next, next, acc)
        end

      :eof ->
        {[error("unclosed HTML comment `<!--`", open, byte_size(src)) | acc], byte_size(src)}
    end
  end

  defp comment_fragment(acc, start, stop) when stop > start,
    do: [{:comment, :html, %{start: start, stop: stop}} | acc]

  defp comment_fragment(acc, _start, _stop), do: acc

  defp eex_tag(src, start) do
    case rest_at(src, start) do
      "<%!--" <> _ ->
        delimited(src, start, start + 5, "--%>", :eex, "unclosed EEx comment `<%!--`")

      "<%#" <> _ ->
        delimited(src, start, start + 3, "%>", :eex, "unclosed EEx comment `<%#`")

      <<"<%", marker, _::binary>> when marker in [?=, ?/, ?|] ->
        eex(src, start, <<marker>>, start + 3)

      _ ->
        eex(src, start, "", start + 2)
    end
  end

  defp eex(src, start, marker, code_start) do
    case find(src, "%>", code_start) do
      {:ok, at} ->
        code = binary_part(src, code_start, at - code_start)
        meta = %{start: start, stop: at + 2, code_start: code_start, code_stop: at}
        {eex_token(classify(code), marker, meta), at + 2}

      :error ->
        {error("unclosed EEx tag `<%`", start, byte_size(src)), byte_size(src)}
    end
  end

  # EEx drops the `/` and `|` markers from clause and end tags, and its
  # engine rejects them on every other tag.
  defp eex_token(kind, marker, meta) when marker in ["/", "|"] and kind in [:middle, :end],
    do: {:eex, kind, "", meta}

  defp eex_token(_kind, marker, meta) when marker in ["/", "|"],
    do: error("unsupported EEx syntax `<%#{marker}`", meta.start, meta.stop)

  defp eex_token(kind, marker, meta), do: {:eex, kind, marker, meta}

  # Let EEx find block boundaries from the code's Elixir tokens, so comments,
  # Unicode identifiers such as `ÿdo` and names such as `else!` count as
  # LiveView counts them. The space keeps code such as `# x` or `= x` from
  # reading as another tag. `code` holds no `%>`, so the tag always closes.
  defp classify(code) do
    # EEx needs a `do`, `end`, `->` or clause keyword token to find a
    # boundary, so code without those substrings is a plain expression.
    # Most tags are, and tokenizing them dominates the lexer's cost.
    if boundary_word?(code), do: eex_kind(code), else: :expr
  end

  defp eex_kind(code) do
    {:ok, [{kind, _marker, _code, _meta}, {:eof, _}]} = EEx.tokenize("<% " <> code <> "%>")

    case kind do
      :start_expr -> :start
      :middle_expr -> :middle
      :end_expr -> :end
      :expr -> :expr
    end
  end

  defp close_tag(src, start) do
    {name, after_name} = name(src, start + 2)
    after_space = skip_whitespace(src, after_name)

    case rest_at(src, after_space) do
      ">" <> _ when name != "" ->
        {{:close, name, %{start: start, stop: after_space + 1}}, after_space + 1}

      _ ->
        stop = max(after_space, start + 2)
        {error("malformed closing tag", start, stop), stop}
    end
  end

  # Keep the opening token separate from the reversed list of tokens so the
  # caller can update tag depth even after attribute errors.
  defp open_tag(src, start, name_start) do
    {name, after_name} = name(src, name_start)

    case attrs(src, after_name, [], []) do
      {:ok, attrs, closing, stop, errors} ->
        open = {:open, name, Enum.reverse(attrs), %{start: start, stop: stop, closing: closing}}
        {raw, next} = raw_text(src, name, closing, stop)
        {open, raw ++ errors ++ [open], next}

      {:eof, attrs, errors} ->
        stop = byte_size(src)
        open = {:open, name, Enum.reverse(attrs), %{start: start, stop: stop, closing: :normal}}
        {open, [error("unclosed tag `<#{name}`", start, stop) | errors] ++ [open], stop}
    end
  end

  # LiveView tokenizes EEx before HTML. Recognize `<%= ... %>` even inside
  # otherwise raw script and style bodies.
  defp raw_text(src, name, :normal, from) when name in @raw_text_tags do
    stop =
      case Regex.run(~r/<\/#{name}\s*>/i, src, offset: from, return: :index) do
        [{at, _length}] -> at
        nil -> byte_size(src)
      end

    {raw_segments(src, from, from, stop, []), stop}
  end

  defp raw_text(_src, _name, _closing, from), do: {[], from}

  # `text_start` is where the current text segment starts; `<%%` stays in it.
  defp raw_segments(src, text_start, i, stop, acc) do
    case find(src, "<%", i) do
      {:ok, at} when at < stop ->
        if binary_part(src, at, min(3, byte_size(src) - at)) == "<%%" do
          raw_segments(src, text_start, at + 3, stop, acc)
        else
          {token, next} = eex_tag(src, at)
          raw_segments(src, next, next, stop, [token | flush(acc, text_start, at)])
        end

      _ ->
        flush(acc, text_start, stop)
    end
  end

  defp attrs(src, i, acc, errors) do
    i = skip_whitespace(src, i)

    case rest_at(src, i) do
      "" ->
        {:eof, acc, errors}

      "/>" <> _ ->
        {:ok, acc, :self, i + 2, errors}

      ">" <> _ ->
        {:ok, acc, :normal, i + 1, errors}

      "{" <> _ ->
        braced(src, i, acc, errors, &{:root, {:expr, i + 1, &1}, %{start: i, stop: &1 + 1}})

      _ ->
        attribute(src, i, acc, errors)
    end
  end

  defp attribute(src, start, acc, errors) do
    case attr_name(src, start) do
      {"", _stop} ->
        # A character that cannot start an attribute, such as a stray quote.
        error = error("unexpected character in tag", start, start + 1)
        attrs(src, start + 1, acc, [error | errors])

      {name, name_stop} ->
        after_name = skip_whitespace(src, name_stop)
        bare = named_attr(name, nil, start, name_stop, name_stop)

        case rest_at(src, after_name) do
          "=" <> _ -> attr_value(src, name, start, name_stop, after_name + 1, acc, errors)
          _ -> attrs(src, name_stop, [bare | acc], errors)
        end
    end
  end

  defp attr_value(src, name, start, name_stop, after_equals, acc, errors) do
    i = skip_whitespace(src, after_equals)
    attr = &named_attr(name, &1, start, &2 + 1, name_stop)

    case rest_at(src, i) do
      <<quote, _::binary>> when quote in [?", ?'] ->
        case find(src, <<quote>>, i + 1) do
          {:ok, close} ->
            attrs(src, close + 1, [attr.({:string, quote, i + 1, close}, close) | acc], errors)

          :error ->
            {:eof, acc, [error("unclosed attribute value", i, byte_size(src)) | errors]}
        end

      "{" <> _ ->
        braced(src, i, acc, errors, &attr.({:expr, i + 1, &1}, &1))

      _ ->
        error = error("expected attribute value after `=`", start, i)
        bare = named_attr(name, nil, start, name_stop, name_stop)
        attrs(src, i, [bare | acc], [error | errors])
    end
  end

  # Builds the attribute for the `{...}` at `i` from its closing offset.
  defp braced(src, i, acc, errors, build) do
    case expr(rest_at(src, i + 1), i + 1, 0) do
      {:ok, close} ->
        attrs(src, close + 1, [build.(close) | acc], errors)

      :error ->
        {:eof, acc, [error("unclosed `{` in attribute", i, byte_size(src)) | errors]}
    end
  end

  # Match LiveView's depth counter: only tags that end in `>` and expect a
  # closing tag count, so void, script and style tags do not. The closing
  # tag of a script or style body does not count either. Restore curly
  # interpolation at depth zero.
  defp track_open(no_curly, {:open, name, _attrs, %{closing: :normal}})
       when name in @no_scope_tags, do: no_curly

  defp track_open(nil, {:open, _name, attrs, %{closing: :normal}}) do
    if Enum.any?(attrs, &match?({"phx-no-curly-interpolation", _value, _meta}, &1)), do: 1
  end

  defp track_open(depth, {:open, _name, _attrs, %{closing: :normal}}) when is_integer(depth),
    do: depth + 1

  defp track_open(no_curly, _token), do: no_curly

  defp track_close(no_curly, {:close, name, _meta}) when name in @raw_text_tags, do: no_curly
  defp track_close(1, {:close, _name, _meta}), do: nil
  defp track_close(depth, {:close, _name, _meta}) when is_integer(depth), do: depth - 1
  defp track_close(no_curly, _token), do: no_curly

  # LiveView balances braces even inside strings. Skip only `\{` and `\}`. A
  # string-aware scan would accept expressions LiveView rejects.

  defp expr("", _i, _depth), do: :error
  defp expr("}" <> _, i, 0), do: {:ok, i}
  defp expr("\\}" <> rest, i, depth), do: expr(rest, i + 2, depth)
  defp expr("\\{" <> rest, i, depth), do: expr(rest, i + 2, depth)
  defp expr("}" <> rest, i, depth), do: expr(rest, i + 1, depth - 1)
  defp expr("{" <> rest, i, depth), do: expr(rest, i + 1, depth + 1)
  defp expr(<<_, rest::binary>>, i, depth), do: expr(rest, i + 1, depth)

  defp error(message, start, stop), do: {:error, message, %{start: start, stop: stop}}

  defp named_attr(name, value, start, stop, name_stop),
    do: {name, value, %{start: start, stop: stop, name_start: start, name_stop: name_stop}}

  defp rest_at(src, i), do: binary_part(src, i, byte_size(src) - i)

  defp find(src, pattern, from) do
    case :binary.match(src, pattern, scope: {from, byte_size(src) - from}) do
      {at, _length} -> {:ok, at}
      :nomatch -> :error
    end
  end

  # Each scanner takes the offset of the first byte of `rest` and returns
  # the offset of the first byte it does not accept.

  defp name(src, start) do
    stop = name_end(rest_at(src, start), start)
    {binary_part(src, start, stop - start), stop}
  end

  defp name_end(<<c, rest::binary>>, i) when is_name_char(c), do: name_end(rest, i + 1)
  defp name_end(_rest, i), do: i

  defp attr_name(src, start) do
    stop = attr_name_end(rest_at(src, start), start)
    {binary_part(src, start, stop - start), stop}
  end

  defp attr_name_end(<<c, rest::binary>>, i) when is_attr_name_char(c),
    do: attr_name_end(rest, i + 1)

  defp attr_name_end(_rest, i), do: i

  # Scans for the end of an HTML comment or the next EEx tag in it. A hand
  # scan avoids building a matcher for two patterns on every fragment.
  defp comment_stop("-->" <> _, i), do: {:close, i}
  defp comment_stop("<%" <> _, i), do: {:eex, i}
  defp comment_stop(<<_, rest::binary>>, i), do: comment_stop(rest, i + 1)
  defp comment_stop("", _i), do: :eof

  defp boundary_word?("do" <> _), do: true
  defp boundary_word?("end" <> _), do: true
  defp boundary_word?("->" <> _), do: true
  defp boundary_word?("else" <> _), do: true
  defp boundary_word?("catch" <> _), do: true
  defp boundary_word?("rescue" <> _), do: true
  defp boundary_word?("after" <> _), do: true
  defp boundary_word?(<<_, rest::binary>>), do: boundary_word?(rest)
  defp boundary_word?(""), do: false

  defp skip_whitespace(src, i), do: whitespace_end(rest_at(src, i), i)

  defp whitespace_end(<<c, rest::binary>>, i) when is_whitespace(c),
    do: whitespace_end(rest, i + 1)

  defp whitespace_end(_rest, i), do: i
end
