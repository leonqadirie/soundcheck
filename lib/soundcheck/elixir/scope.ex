defmodule Soundcheck.Elixir.Scope do
  @moduledoc false
  # Follows aliases through a source file in lexical order. `Macro.Env`
  # applies shadowing and prefix expansion as the compiler does.
  #
  # Two expansions read different tables:
  #
  #   * `expand_at/2` reads the environment in effect at one statement, so
  #     a later alias does not change an earlier `use`, `import` or
  #     `on_mount`.
  #   * `expand/2` reads a module's final alias map (`Entry.aliases`).
  #     Checks use it for ASTs inside function bodies. It sees the last
  #     alias for a name and no aliases defined inside functions.

  @type env :: Macro.Env.t()
  @type aliases :: %{atom() => module()}
  @type scoped :: [{Macro.t(), env()}]

  @doc "The empty environment a source file starts in."
  @spec root() :: env()
  def root, do: Code.env_for_eval([])

  @doc """
  Pairs each statement of `body` with the environment after its own alias,
  if it defines one, and returns the environment after the last statement.
  `module_name` is the enclosing module (`nil` at the top level); it
  resolves `__MODULE__` and the alias a nested `defmodule` introduces.
  """
  @spec scoped(Macro.t(), module() | nil, env()) :: {scoped(), env()}
  def scoped(body, module_name, env) do
    body
    |> statements()
    |> Enum.map_reduce(env, fn statement, env ->
      env = define(statement, env, module_name)
      {{statement, env}, env}
    end)
  end

  @doc "The alias map of `env`, keyed by the short name without `Elixir.`."
  @spec aliases(env()) :: aliases()
  def aliases(env) do
    Map.new(env.aliases, fn {short, full} ->
      "Elixir." <> name = Atom.to_string(short)
      {String.to_existing_atom(name), full}
    end)
  end

  @doc """
  Expands an alias AST in the environment of one statement. Returns the
  module atom, or the AST itself when the alias is not a literal.
  """
  @spec expand_at(Macro.t(), env()) :: module() | Macro.t()
  def expand_at({:__aliases__, _meta, segments} = ast, env) do
    if Enum.all?(segments, &is_atom/1), do: resolve(segments, env, nil), else: ast
  end

  def expand_at(ast, _env), do: ast

  @doc """
  Expands an alias AST against a module's final alias map. Returns the
  module atom, or the AST itself when the alias is not a literal.
  """
  @spec expand(Macro.t(), aliases()) :: module() | Macro.t()
  def expand({:__aliases__, _meta, segments} = ast, aliases) do
    if Enum.all?(segments, &is_atom/1), do: expand_segments(segments, aliases), else: ast
  end

  def expand(atom, _aliases) when is_atom(atom), do: atom
  def expand(ast, _aliases), do: ast

  defp expand_segments([first | rest] = segments, aliases) do
    case aliases do
      %{^first => full} -> Module.concat([full | rest])
      _none -> Module.concat(segments)
    end
  end

  @doc "The statements of a block body."
  @spec statements(Macro.t()) :: [Macro.t()]
  def statements({:__block__, _meta, statements}), do: statements
  def statements(statement), do: [statement]

  defp define({:alias, meta, [{:__aliases__, _, segments} | opts]}, env, module_name),
    do: define_alias(env, meta, segments, as(opts), module_name)

  # `require Module, as: Name` aliases the module as `alias` does; a plain
  # `require` defines no alias.
  defp define({:require, meta, [{:__aliases__, _, segments} | opts]}, env, module_name) do
    case as(opts) do
      [] -> env
      as -> define_alias(env, meta, segments, as, module_name)
    end
  end

  defp define({:alias, meta, [{{:., _, [prefix, :{}]}, _, children} | _opts]}, env, module_name) do
    case group_base(prefix) do
      nil ->
        env

      base ->
        Enum.reduce(children, env, fn
          {:__aliases__, _, segments}, env ->
            define_alias(env, meta, base ++ segments, [], module_name)

          _child, env ->
            env
        end)
    end
  end

  # `defmodule Child` inside `Parent` aliases `Child` to `Parent.Child`.
  defp define({:defmodule, meta, [{:__aliases__, _, [first | _]} | _]}, env, module_name)
       when is_atom(first) and not is_nil(module_name),
       do: put_alias(env, meta, Module.concat(module_name, first), as: Module.concat([first]))

  defp define(_statement, env, _module_name), do: env

  # The segments before the braces of `alias Base.{A, B}` or
  # `alias __MODULE__.{A, B}`.
  defp group_base({:__aliases__, _, base}), do: base
  defp group_base({:__MODULE__, _, context} = self) when is_atom(context), do: [self]
  defp group_base(_prefix), do: nil

  defp define_alias(env, meta, segments, as, module_name) do
    segments = normalize_module_segment(segments)

    if Enum.all?(segments, &is_atom/1),
      do: put_alias(env, meta, resolve(segments, env, module_name), as),
      else: env
  end

  # Without `:as`, `Macro.Env.define_alias/4` names the alias after the
  # module's last segment.
  defp put_alias(env, meta, module, opts) do
    case Macro.Env.define_alias(env, meta, module, [trace: false] ++ opts) do
      {:ok, env} -> env
      {:error, _reason} -> env
    end
  end

  defp as([opts]) when is_list(opts) do
    case Keyword.keyword?(opts) && opts[:as] do
      {:__aliases__, _, [as]} when is_atom(as) -> [as: Module.concat([as])]
      _default -> []
    end
  end

  defp as(_opts), do: []

  # `alias __MODULE__.Child` parses the leading `__MODULE__` as a call node.
  defp normalize_module_segment([{:__MODULE__, _meta, context} | rest]) when is_atom(context),
    do: [:__MODULE__ | rest]

  defp normalize_module_segment(segments), do: segments

  defp resolve([:__MODULE__ | rest], _env, module_name) when not is_nil(module_name),
    do: Module.concat([module_name | rest])

  defp resolve(segments, env, _module_name) do
    case Macro.Env.expand_alias(env, [], segments, trace: false) do
      {:alias, module} -> module
      :error -> Module.concat(segments)
    end
  end

  @doc """
  Returns the module a `defmodule` name AST defines inside `parent` (`nil`
  at the top level): a nested `defmodule Child` inside `Parent` defines
  `Parent.Child`. A leading `__MODULE__` stands for `parent`, so
  `defmodule __MODULE__.Child` defines `Parent.Child` too, and `Child` at
  the top level, where `__MODULE__` is `nil`. Names built from other
  expressions (`defmodule unquote(name)`) have no literal module and return
  `nil`.
  """
  @spec module_name(Macro.t(), module() | nil) :: module() | nil
  def module_name({:__aliases__, meta, [{:__MODULE__, _, context} | segments]}, parent)
      when is_atom(context), do: module_name({:__aliases__, meta, segments}, parent)

  def module_name({:__aliases__, _meta, segments}, parent) do
    cond do
      not Enum.all?(segments, &is_atom/1) -> nil
      parent -> Module.concat([parent | segments])
      true -> Module.concat(segments)
    end
  end

  def module_name(_name, _parent), do: nil
end
