defmodule Soundcheck.Elixir.Phoenix.Router do
  @moduledoc false
  # Reads `live` routes and `live_session` hooks from a router's source.
  # Both walks descend into any call with a `do` block, so they reach
  # through wrapper macros such as `ash_authentication_live_session`.

  alias Soundcheck.Elixir.Phoenix.Hook
  alias Soundcheck.Elixir.Scope

  defmodule LiveRoute do
    @moduledoc false
    # One `live` call in a router. `path` includes the prefixes of the
    # scopes around the call.
    @enforce_keys [:path, :line, :column]
    defstruct [:path, :line, :column]

    @type t :: %__MODULE__{path: String.t(), line: pos_integer(), column: pos_integer()}
  end

  @doc "Every literal `live` route among `statements`, with scope prefixes, in source order."
  @spec live_routes([Macro.t()]) :: [LiveRoute.t()]
  def live_routes(statements), do: live_declarations(statements, "/")

  @doc """
  The hooks every `live_session` among `scoped` declares, in source order.
  Hooks in nested blocks expand in the environment of the top-level
  statement around them.
  """
  @spec hooks(Scope.scoped(), Path.t()) :: [Hook.t()]
  def hooks(scoped, file),
    do: Enum.flat_map(scoped, fn {statement, env} -> router_hooks(statement, env, file) end)

  defp live_declarations(statements, prefix) do
    Enum.flat_map(statements, fn
      {:live, meta, [path | _]} when is_binary(path) ->
        [%LiveRoute{path: join_path(prefix, path), line: meta[:line], column: meta[:column]}]

      {block_form, _, args} when is_atom(block_form) and is_list(args) ->
        case do_block(args) do
          nil ->
            []

          block ->
            live_declarations(statements(block), join_path(prefix, scope_path(block_form, args)))
        end

      _statement ->
        []
    end)
  end

  defp router_hooks({form, _, args}, env, file) when is_atom(form) and is_list(args) do
    nested =
      if block = do_block(args),
        do: block |> statements() |> Enum.flat_map(&router_hooks(&1, env, file)),
        else: []

    session = if live_session?(form), do: session_hooks(args), else: []
    Enum.flat_map(session, &Hook.parse(&1, env, file)) ++ nested
  end

  defp router_hooks(_statement, _env, _file), do: []

  # `live_session` and wrappers such as `ash_authentication_live_session`.
  defp live_session?(form), do: form |> Atom.to_string() |> String.ends_with?("live_session")

  defp session_hooks(args) do
    case Enum.find_value(args, &(Keyword.keyword?(&1) && &1[:on_mount])) do
      hooks when is_list(hooks) -> hooks
      nil -> []
      hook -> [hook]
    end
  end

  defp statements({:__block__, _meta, statements}), do: statements
  defp statements(statement), do: [statement]

  defp do_block(args), do: Enum.find_value(args, &(Keyword.keyword?(&1) && &1[:do]))

  defp scope_path(:scope, [path | _]) when is_binary(path), do: path

  defp scope_path(:scope, args),
    do: Enum.find_value(args, "", &(Keyword.keyword?(&1) && is_binary(&1[:path]) && &1[:path]))

  defp scope_path(_block_form, _args), do: ""

  defp join_path(prefix, path) do
    case String.split(prefix, "/", trim: true) ++ String.split(path, "/", trim: true) do
      [] -> "/"
      segments -> Enum.map_join(segments, &("/" <> &1))
    end
  end
end
