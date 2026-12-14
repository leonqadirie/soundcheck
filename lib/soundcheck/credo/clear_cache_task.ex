defmodule Soundcheck.Credo.ClearCacheTask do
  @moduledoc false
  # Release graph memory in long-lived VMs. Plugin startup also clears the
  # cache in case the previous run crashed before shutdown.

  use Credo.Execution.Task

  @impl true
  def call(exec) do
    Soundcheck.Cache.clear()
    exec
  end
end
