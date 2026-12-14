defmodule Soundcheck.JS.Tokens do
  @moduledoc false

  alias Soundcheck.JS.Lexer

  @open_brackets ["(", "[", "{"]
  @close_brackets [")", "]", "}"]

  # Only the innermost open bracket can match. Treat mismatched closers as
  # ordinary tokens.

  # An unmatched opener stands in for its own closer and yields no items.
  @spec arguments([Lexer.token()]) :: {[[Lexer.token()]], Lexer.token()}
  def arguments([open | _] = tokens) do
    case enclosed(tokens) do
      {:ok, inner, close, _rest} -> {split_commas(inner, [], []), close}
      :error -> {[], open}
    end
  end

  @spec enclosed([Lexer.token()]) ::
          {:ok, [Lexer.token()], Lexer.token(), [Lexer.token()]} | :error
  def enclosed([{:punct, open, _, _} | rest]) when open in @open_brackets,
    do: enclosed(rest, [open], [])

  defp enclosed([], _stack, _inner), do: :error

  defp enclosed([{:punct, open, _, _} = token | rest], stack, inner) when open in @open_brackets,
    do: enclosed(rest, [open | stack], [token | inner])

  defp enclosed([{:punct, close, _, _} = token | rest], [open | outer] = stack, inner)
       when close in @close_brackets do
    cond do
      not pair?(open, close) -> enclosed(rest, stack, [token | inner])
      outer == [] -> {:ok, Enum.reverse(inner), token, rest}
      true -> enclosed(rest, outer, [token | inner])
    end
  end

  defp enclosed([token | rest], stack, inner), do: enclosed(rest, stack, [token | inner])

  defp pair?("(", ")"), do: true
  defp pair?("[", "]"), do: true
  defp pair?("{", "}"), do: true
  defp pair?(_open, _close), do: false

  # Split only at top-level commas. Preserve empty items between commas but
  # ignore a trailing comma.
  defp split_commas([], [], items), do: Enum.reverse(items)
  defp split_commas([], item, items), do: Enum.reverse([Enum.reverse(item) | items])

  defp split_commas([{:punct, ",", _, _} | rest], item, items),
    do: split_commas(rest, [], [Enum.reverse(item) | items])

  defp split_commas([{:punct, open, _, _} = token | rest] = tokens, item, items)
       when open in @open_brackets do
    case enclosed(tokens) do
      {:ok, inner, close, rest} ->
        split_commas(rest, [close | Enum.reverse(inner, [token | item])], items)

      :error ->
        split_commas(rest, [token | item], items)
    end
  end

  defp split_commas([token | rest], item, items), do: split_commas(rest, [token | item], items)
end
