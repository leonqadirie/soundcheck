defmodule Soundcheck.Graph.LiveHosts do
  @moduledoc false

  @enforce_keys [:routed, :by_module, :unreadable]
  defstruct [:routed, :by_module, :unreadable]

  @type t :: %__MODULE__{
          routed: MapSet.t(module()),
          by_module: %{module() => [module()]},
          unreadable: MapSet.t(module())
        }

  @doc "Whether a live route renders `module`."
  @spec routed?(t(), module()) :: boolean()
  def routed?(%__MODULE__{routed: routed}, module), do: MapSet.member?(routed, module)

  @doc "The routed LiveViews that name `module`, sorted."
  @spec hosts(t(), module()) :: [module()]
  def hosts(%__MODULE__{by_module: by_module}, module), do: Map.get(by_module, module, [])

  @doc """
  The LiveViews that can be the root view while `module`'s code runs:
  `module` itself when a live route renders it, then its hosts.
  """
  @spec roots(t(), module()) :: [module()]
  def roots(%__MODULE__{} = hosts, module) do
    own = if routed?(hosts, module), do: [module], else: []
    own ++ hosts(hosts, module)
  end

  @doc "Whether `module` is a routed LiveView that loads without debug info."
  @spec unreadable?(t(), module()) :: boolean()
  def unreadable?(%__MODULE__{unreadable: unreadable}, module),
    do: MapSet.member?(unreadable, module)
end
