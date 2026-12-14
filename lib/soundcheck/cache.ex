defmodule Soundcheck.Cache do
  @moduledoc false
  # The GenServer keeps ETS alive across Credo tasks. Callers read and write
  # directly. Without the plugin, no one clears stale entries between runs,
  # so a miss must never start the cache.
  #
  # Use persistent terms for large values that many tasks read but write
  # only once per run. Reads avoid a copy, but replacing or erasing a value
  # makes the VM scan every process. Track shared keys in ETS for cleanup.

  use GenServer

  @table :soundcheck_cache

  @missing_table_hint "soundcheck plugin not registered: every check rebuilds the graph; " <>
                        "add {Soundcheck, []} to plugins in .credo.exs"
  @hint_emitted_key {__MODULE__, :missing_table_hint_emitted}

  @doc "Starts the cache owner. Fails with `{:already_started, pid}` when running."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Returns the value at `key`, or `default` on a miss or a missing table."
  @spec get(term(), term()) :: term()
  def get(key, default \\ nil) do
    if table_exists?() do
      case :ets.lookup(@table, key) do
        [{^key, value}] -> value
        [] -> default
      end
    else
      warn_missing_table()
      default
    end
  end

  @doc "Stores `value` at `key`. A no-op when the table is missing."
  @spec put(term(), term()) :: :ok
  def put(key, value) do
    if table_exists?(), do: :ets.insert(@table, {key, value}), else: warn_missing_table()
    :ok
  end

  @doc """
  Stores `value` at `key` as a persistent term, which processes read
  without copying. Write once per run: replacing a value makes the VM scan
  every process. A no-op when the table is missing.
  """
  @spec put_shared(term(), term()) :: :ok
  def put_shared(key, value) do
    if table_exists?() do
      :ets.insert(@table, {{__MODULE__, :shared, key}, true})
      :persistent_term.put({__MODULE__, :shared, key}, value)
    else
      warn_missing_table()
    end

    :ok
  end

  @doc "Returns the value `put_shared/2` stored at `key`, or `default`."
  @spec get_shared(term(), term()) :: term()
  def get_shared(key, default \\ nil),
    do: :persistent_term.get({__MODULE__, :shared, key}, default)

  @doc "Deletes every entry, shared ones included. A no-op when the table is missing."
  @spec clear() :: :ok
  def clear do
    if table_exists?() do
      for [key] <- :ets.match(@table, {{__MODULE__, :shared, :"$1"}, :_}),
          do: :persistent_term.erase({__MODULE__, :shared, key})

      :ets.delete_all_objects(@table)
    end

    :ok
  end

  @doc "Returns `true` when the cache table exists."
  @spec available?() :: boolean()
  def available?, do: table_exists?()

  defp table_exists?, do: :ets.whereis(@table) != :undefined

  # Several checks can see the flag unset at once. Atomic registration picks
  # one helper to print the hint. Use a helper because the caller may
  # already have a registered name. Wait for it so stderr includes the hint
  # when the call returns.
  defp warn_missing_table do
    if not hint_emitted?(), do: claim_and_emit_hint()
    :ok
  end

  defp claim_and_emit_hint do
    {pid, ref} =
      spawn_monitor(fn ->
        if claim_registered?() and not hint_emitted?() do
          :persistent_term.put(@hint_emitted_key, true)
          IO.puts(:stderr, @missing_table_hint)
        end
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    end
  end

  defp claim_registered? do
    Process.register(self(), __MODULE__.MissingTableHintClaim)
    true
  rescue
    ArgumentError -> false
  end

  defp hint_emitted?, do: :persistent_term.get(@hint_emitted_key, false)

  @impl true
  def init(_opts) do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [
        :set,
        :public,
        :named_table,
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    {:ok, nil}
  end
end
