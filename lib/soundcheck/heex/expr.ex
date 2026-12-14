defmodule Soundcheck.Heex.Expr do
  @moduledoc false
  # Parse from line 1, column 1 and map the metadata ourselves. Elixir 1.18
  # applies a column offset to every line, but only the first line shares
  # its prefix with the surrounding template.

  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.OffsetMap

  @spec parse(String.t(), OffsetMap.position(), OffsetMap.t(), Path.t()) :: Node.expr()
  def parse(code, start, %OffsetMap{} = map, file) do
    opts = [columns: true, token_metadata: true, file: file, emit_warnings: false]

    case Code.string_to_quoted(code, opts) do
      {:ok, ast} ->
        ast |> Soundcheck.Columns.normalize_ast(code) |> OffsetMap.remap_ast(map, start)

      {:error, reason} ->
        {:error, reason}
    end
  end
end
