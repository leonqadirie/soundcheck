defmodule Soundcheck.ColumnsTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Columns
  alias Soundcheck.Heex.Parser
  alias Soundcheck.Heex.Reads
  alias Soundcheck.LineIndex
  alias Soundcheck.Span

  test "byte offsets and exclusive ends count codepoints" do
    text = "é e\u0301👩‍💻"
    index = LineIndex.new("x\n" <> text)
    assert LineIndex.position(index, 2 + byte_size(text)) == {2, 8}
    assert Span.covering("x", [line: 2, column: 1], text).stop == {2, 8}
    assert Columns.count(<<"é", 255>>) == 3
  end

  test "Elixir tokens and closing delimiters use codepoint columns" do
    source = "\"e\u0301\"; foo()"
    ast = Code.string_to_quoted!(source, columns: true, token_metadata: true)
    {:__block__, _, [_, {:foo, meta, []}]} = Columns.normalize_ast(ast, source)
    assert meta[:column] == 7
    assert meta[:closing][:column] == 11
  end

  test "HEEx offsets include combined characters before and inside the expression" do
    template = Parser.parse("e\u0301{\"e\u0301\" <> @name}")
    assert [%{span: %{start: {1, 12}, stop: {1, 17}}}] = Reads.assigns(template)
  end
end
