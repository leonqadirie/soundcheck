defmodule Soundcheck.CacheHint do
  @moduledoc false
  # Mirror the cache's persistent key so tests can reset the once-per-VM
  # hint. A key mismatch would prevent the hint from printing again.

  @key {Soundcheck.Cache, :missing_table_hint_emitted}

  @doc "Marks the hint as printed, which silences it."
  def silence, do: :persistent_term.put(@key, true)

  @doc "Forgets that the hint was printed, so the next access prints it again."
  def reset do
    :persistent_term.erase(@key)
    :ok
  end
end
