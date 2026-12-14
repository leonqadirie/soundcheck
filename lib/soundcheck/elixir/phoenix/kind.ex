defmodule Soundcheck.Elixir.Phoenix.Kind do
  @moduledoc false
  # Source `use` calls only suggest a module's kind;
  # `Beam.Introspect.live/1` checks the compiled module.

  @type t :: :live_view | :live_component | :component | :router | :other

  @kinds %{
    Phoenix.LiveView => :live_view,
    Phoenix.LiveComponent => :live_component,
    Phoenix.Component => :component,
    Phoenix.Router => :router
  }

  @use_kinds %{
    live_view: :live_view,
    live_component: :live_component,
    html: :component,
    component: :component,
    router: :router
  }

  @doc """
  The kind the first recognized `use` suggests: a Phoenix module, or an
  atom argument such as `use MyAppWeb, :live_view`. `:other` when none
  matches. Takes the `module` and `args` of each `use` in source order.
  """
  @spec from_uses([%{module: module() | Macro.t(), args: [Macro.t()]}]) :: t()
  def from_uses(uses) do
    Enum.find_value(uses, :other, fn
      %{module: module, args: [kind | _]} when is_atom(module) and is_atom(kind) ->
        Map.get(@kinds, module) || Map.get(@use_kinds, kind)

      %{module: module} when is_atom(module) ->
        Map.get(@kinds, module)

      _use ->
        nil
    end)
  end
end
