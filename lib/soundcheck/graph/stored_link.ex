defmodule Soundcheck.Graph.StoredLink do
  @moduledoc false
  # Wrap stored values so graph accessors can reject links that still
  # contain identifiers instead of graph entries.

  @enforce_keys [:link, :value]
  defstruct [:link, :value]

  @type t :: %__MODULE__{link: Soundcheck.Graph.link(), value: term()}
end
