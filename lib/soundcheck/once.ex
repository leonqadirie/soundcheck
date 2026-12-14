defmodule Soundcheck.Once do
  @moduledoc false
  # Credo checks can request the same facts concurrently. Claim each missing
  # key separately so unrelated work proceeds. The claimant computes in its
  # own process, keeping large values out of the server and exceptions on
  # the caller's stack.
  #
  # A failed computation stores nothing. Waiters compete to retry. Without
  # the plugin's cache services, callers compute directly without storing
  # results.

  use GenServer

  alias Soundcheck.Cache

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Returns the result of `fun` for `key`, computing it at most once per run.

  `fun` must be a pure function of `key`: the result is shared across all
  callers.
  """
  @spec run(term(), (-> value)) :: value when value: term()
  def run(key, fun) when is_function(fun, 0) do
    cache_key = {__MODULE__, key}

    case Cache.get(cache_key, :miss) do
      {:ok, value} -> value
      :miss -> if shared?(), do: claim(cache_key, fun), else: fun.()
    end
  end

  @doc """
  Returns `{:ok, value}` when `put/2` stored a value for `key` in this run,
  and `:miss` otherwise. Never waits.

  `fetch/1` and `put/2` serve a caller that computes many keys in one pass
  and cannot hold a claim on each: `run/2` inside `run/2` deadlocks when
  two callers claim the same two keys in opposite orders. Two callers that
  miss the same key both compute it.
  """
  @spec fetch(term()) :: {:ok, term()} | :miss
  def fetch(key), do: Cache.get({__MODULE__, :put, key}, :miss)

  @doc "Stores `value` for `key`, for `fetch/1` to return."
  @spec put(term(), term()) :: :ok
  def put(key, value), do: Cache.put({__MODULE__, :put, key}, {:ok, value})

  @doc """
  Like `run/2`, but stores the result as a persistent term, so callers
  read it without copying. Use it for large values computed once per run.
  """
  @spec run_shared(term(), (-> value)) :: value when value: term()
  def run_shared(key, fun) when is_function(fun, 0) do
    if shared?() do
      # The computation's own result is `:ok`, so the cache table never
      # holds a copy of the value.
      run({:shared, key}, fn -> Cache.put_shared(key, fun.()) end)
      Cache.get_shared(key)
    else
      fun.()
    end
  end

  defp shared?, do: Cache.available?() and Process.whereis(__MODULE__) != nil

  defp claim(cache_key, fun) do
    case GenServer.call(__MODULE__, {:claim, cache_key}, :infinity) do
      :compute ->
        compute(cache_key, fun)

      :released ->
        # Retry the claim if the previous owner failed before storing a
        # value.
        case Cache.get(cache_key, :miss) do
          {:ok, value} -> value
          :miss -> claim(cache_key, fun)
        end
    end
  end

  defp compute(cache_key, fun) do
    value = fun.()
    Cache.put(cache_key, {:ok, value})
    value
  after
    GenServer.cast(__MODULE__, {:release, cache_key})
  end

  # Monitor claimants so a timed-out Credo task cannot strand its waiters.
  # Index claims by monitor reference too, so `:DOWN` needs no scan.

  @impl true
  def init(_opts), do: {:ok, %{claims: %{}, keys: %{}}}

  @impl true
  def handle_call({:claim, cache_key}, {pid, _tag} = from, state) do
    case state.claims do
      %{^cache_key => claim} ->
        {:noreply, put_in(state.claims[cache_key], %{claim | waiters: [from | claim.waiters]})}

      %{} ->
        if Cache.get(cache_key, :miss) == :miss do
          ref = Process.monitor(pid)

          {:reply, :compute,
           %{
             claims: Map.put(state.claims, cache_key, %{ref: ref, waiters: []}),
             keys: Map.put(state.keys, ref, cache_key)
           }}
        else
          # The claimant stored the value and released the key between the
          # caller's cache read and this call.
          {:reply, :released, state}
        end
    end
  end

  @impl true
  def handle_cast({:release, cache_key}, state) do
    case state.claims do
      %{^cache_key => %{ref: ref}} ->
        Process.demonitor(ref, [:flush])
        {:noreply, release(state, cache_key, ref)}

      %{} ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case state.keys do
      %{^ref => cache_key} -> {:noreply, release(state, cache_key, ref)}
      %{} -> {:noreply, state}
    end
  end

  defp release(state, cache_key, ref) do
    {%{waiters: waiters}, claims} = Map.pop!(state.claims, cache_key)
    Enum.each(waiters, &GenServer.reply(&1, :released))
    %{claims: claims, keys: Map.delete(state.keys, ref)}
  end
end
