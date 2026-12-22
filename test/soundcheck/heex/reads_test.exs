defmodule Soundcheck.Heex.ReadsTest do
  use Soundcheck.HeexCase

  alias Soundcheck.Heex.Reads

  defp unconditional(source),
    do: source |> Parser.parse() |> Reads.unconditional() |> Enum.map(& &1.key)

  test "an :if element reads its condition on every render, and nothing else" do
    assert unconditional("<p :if={@a} class={@b}>{@c}</p>{@d}") == [:a, :d]
  end

  test "an expression reads what it evaluates on every render" do
    for {expression, keys} <- [
          {"@a && @b", [:a]},
          {"@a || @b", [:a]},
          {"if @a, do: @b, else: @c", [:a]},
          {"case @a do nil -> @b; _ -> @c end", [:a]},
          {"for x <- @a, do: x + @b", [:a]},
          {"Enum.map(@a, fn x -> x + @b end)", [:a]},
          {"Enum.map(@a, &(&1 + @b))", [:a]},
          {"f(@a, @b)", [:a, :b]}
        ] do
      assert unconditional("<p>{#{expression}}</p>") == keys, expression
    end

    assert unconditional("<%= if @a do %>{@b}<% end %>") == [:a]
  end

  test "a :for element reads its generator on every render, and nothing else" do
    assert unconditional("<p :for={x <- @a} class={@b}>{@c}</p>{@d}") == [:a, :d]
    assert unconditional("<p :if={@b} :for={x <- @a}>{@c}</p>") == [:a]
  end
end
