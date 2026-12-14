defmodule Soundcheck.Graph.RouteHooks do
  @moduledoc false

  alias Soundcheck.Route

  @enforce_keys [:by_view]
  defstruct [:by_view]

  @type t :: %__MODULE__{by_view: %{module() => [Route.mount_hook()]}}
end
