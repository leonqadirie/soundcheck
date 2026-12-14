defmodule Soundcheck.Heex.Template do
  @moduledoc false
  # Several owners can share the same file and start position. Keep the
  # recovered tree usable even when `errors` lists syntax problems.

  alias Soundcheck.Heex.Node

  @enforce_keys [:id, :file, :origin, :root]
  defstruct [:id, :file, :origin, :owner, :root, errors: []]

  @type t :: %__MODULE__{
          id: {Path.t(), Soundcheck.Span.position()},
          file: Path.t(),
          origin: :sigil | :file,
          owner: {module(), atom()} | nil,
          root: [Node.t()],
          errors: [Node.Error.t()]
        }
end
