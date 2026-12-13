defmodule Soundcheck.Columns do
  @moduledoc false

  @doc "Counts source columns in Unicode codepoints, falling back to bytes for invalid UTF-8."
  @spec count(binary()) :: non_neg_integer()
  def count(text), do: count(text, 0, byte_size(text))

  defp count(<<>>, n, _bytes), do: n
  defp count(<<_::utf8, rest::binary>>, n, bytes), do: count(rest, n + 1, bytes)
  defp count(_invalid, _n, bytes), do: bytes

  @doc "Splits text after up to n codepoints."
  @spec split(binary(), non_neg_integer()) :: {binary(), binary()}
  def split(text, n) do
    rest = drop(text, n)
    {binary_part(text, 0, byte_size(text) - byte_size(rest)), rest}
  end

  defp drop(text, 0), do: text
  defp drop(<<_::utf8, rest::binary>>, n), do: drop(rest, n - 1)
  defp drop(text, _n), do: text

  # Probe the parser because Elixir versions can differ in how they advance
  # columns across a string containing a multi-codepoint grapheme.
  {:__block__, _, [_, {:x, meta, _}]} = Code.string_to_quoted!("\"e\u0301\"; x", columns: true)
  @grapheme_columns meta[:column] == 6

  @doc "Converts Elixir AST columns before applying any template offsets."
  @spec normalize_ast(Macro.t(), String.t()) :: Macro.t()
  def normalize_ast(ast, source) do
    if @grapheme_columns and Regex.match?(~r/[^\x00-\x7f]/, source) do
      lines =
        for {text, line} <- Enum.with_index(String.split(source, "\n"), 1),
            String.length(text) != count(text),
            into: %{},
            do: {line, text}

      normalize_lines(ast, lines)
    else
      ast
    end
  end

  defp normalize_lines(ast, lines) when map_size(lines) == 0, do: ast

  defp normalize_lines(ast, lines) do
    Macro.prewalk(ast, fn node -> Macro.update_meta(node, &normalize_meta(&1, lines)) end)
  end

  defp normalize_meta(meta, lines) do
    line = lines[meta[:line]]

    Enum.map(meta, fn
      {:column, column} when is_binary(line) and is_integer(column) ->
        {prefix, _rest} = String.split_at(line, column - 1)
        {:column, count(prefix) + 1}

      {key, nested} when is_list(nested) ->
        if Keyword.keyword?(nested) and Keyword.has_key?(nested, :line),
          do: {key, normalize_meta(nested, lines)},
          else: {key, nested}

      pair ->
        pair
    end)
  end
end
