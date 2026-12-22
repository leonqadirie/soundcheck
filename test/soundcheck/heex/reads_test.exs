defmodule Soundcheck.Heex.ReadsTest do
  use Soundcheck.HeexCase

  alias Soundcheck.Heex.Reads

  defp unconditional(source),
    do: source |> Parser.parse() |> Reads.unconditional() |> Enum.map(& &1.key)

  test "an :if element reads its condition on every render, and nothing else" do
    assert unconditional("<p :if={@a} class={@b}>{@c}</p>{@d}") == [:a, :d]
  end

  test "a :for element reads its generator on every render, and nothing else" do
    assert unconditional("<p :for={x <- @a} class={@b}>{@c}</p>{@d}") == [:a, :d]
    assert unconditional("<p :if={@b} :for={x <- @a}>{@c}</p>") == [:a]
  end
end
