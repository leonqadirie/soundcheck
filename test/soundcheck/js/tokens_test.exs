defmodule Soundcheck.JS.TokensTest do
  use ExUnit.Case, async: true

  alias Soundcheck.JS.Lexer
  alias Soundcheck.JS.Tokens

  test "splits top-level arguments and preserves an empty argument before a nested call" do
    tokens = Lexer.tokenize("(x,,f([a,b], {}),)")
    assert {[[{:ident, "x", _, _}], [], nested], {:punct, ")", _, _}} = Tokens.arguments(tokens)
    assert Enum.map(nested, &elem(&1, 1)) == ~w|f ( [ a , b ] , { } )|
  end

  test "a mismatched closer leaves the opening bracket unmatched" do
    [open | _] = tokens = Lexer.tokenize("([)]")
    assert :error = Tokens.enclosed(tokens)
    assert {[], ^open} = Tokens.arguments(tokens)
  end
end
