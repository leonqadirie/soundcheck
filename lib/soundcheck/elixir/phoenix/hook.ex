defmodule Soundcheck.Elixir.Phoenix.Hook do
  @moduledoc false
  # One `on_mount` hook reference. A bare module implies the `:default`
  # argument. The span covers the module alias even when the caller passes
  # a `{module, arg}` tuple.

  alias Soundcheck.Elixir.Scope
  alias Soundcheck.Span

  @enforce_keys [:module, :arg, :span]
  defstruct [:module, :arg, :span]

  @type t :: %__MODULE__{module: module() | Macro.t(), arg: term(), span: Span.t()}

  @doc "The hooks that module-level `on_mount` calls among `scoped` declare."
  @spec on_mount(Scope.scoped(), Path.t()) :: [t()]
  def on_mount(scoped, file) do
    for {{:on_mount, _, [declared]}, env} <- scoped, hook <- parse(declared, env, file), do: hook
  end

  @doc """
  Reads one declared hook, `Module` or `{Module, arg}`, expanding the module
  in `env`. Returns `[]` when the declaration names no literal module.
  """
  @spec parse(Macro.t(), Scope.env(), Path.t()) :: [t()]
  def parse({{:__aliases__, _, _} = module, arg}, env, file), do: hook(module, arg, env, file)
  def parse({:__aliases__, _, _} = module, env, file), do: hook(module, :default, env, file)
  def parse(_declared, _env, _file), do: []

  defp hook({:__aliases__, meta, _} = module, arg, env, file) do
    [
      %__MODULE__{
        module: Scope.expand_at(module, env),
        arg: arg,
        span: Span.covering(file, meta, Macro.to_string(module))
      }
    ]
  end
end
