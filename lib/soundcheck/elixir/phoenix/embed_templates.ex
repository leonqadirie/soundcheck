defmodule Soundcheck.Elixir.Phoenix.EmbedTemplates do
  @moduledoc false
  # One `embed_templates` call with a literal pattern and literal options.
  # A dynamic pattern or option can change both the file path and the
  # generated function name, so the index skips such calls.

  @enforce_keys [:pattern, :root, :suffix, :line, :column]
  defstruct [:pattern, :root, :suffix, :line, :column]

  @type t :: %__MODULE__{
          pattern: String.t(),
          root: String.t() | nil,
          suffix: String.t(),
          line: pos_integer(),
          column: pos_integer()
        }

  @doc "Every readable `embed_templates` call among `statements`, in source order."
  @spec collect([Macro.t()]) :: [t()]
  def collect(statements) do
    for {:embed_templates, meta, [pattern | rest]} <- statements,
        is_binary(pattern),
        {:ok, root, suffix} <- [options(rest)] do
      %__MODULE__{
        pattern: pattern,
        root: root,
        suffix: suffix,
        line: meta[:line],
        column: meta[:column]
      }
    end
  end

  defp options([]), do: {:ok, nil, ""}

  defp options([opts]) when is_list(opts) do
    with true <- Keyword.keyword?(opts),
         root when is_binary(root) or is_nil(root) <- Keyword.get(opts, :root),
         suffix when is_binary(suffix) <- Keyword.get(opts, :suffix, "") do
      {:ok, root, suffix}
    else
      _not_literal -> :error
    end
  end

  defp options(_args), do: :error
end
