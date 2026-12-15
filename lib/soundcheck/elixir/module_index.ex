defmodule Soundcheck.Elixir.ModuleIndex do
  @moduledoc false
  # Parse with `columns: true, token_metadata: true` to match Credo.
  # ModuleIndex walks modules and function clauses; Scope follows aliases
  # and the Phoenix modules read framework declarations.

  alias Soundcheck.Elixir.Phoenix.Component
  alias Soundcheck.Elixir.Phoenix.EmbedTemplates
  alias Soundcheck.Elixir.Phoenix.Hook
  alias Soundcheck.Elixir.Phoenix.Router
  alias Soundcheck.Elixir.Scope
  alias Soundcheck.Elixir.Sigils
  alias Soundcheck.Heex.Template
  alias Soundcheck.Span

  # Source `use` calls only suggest a module's kind;
  # `Beam.Introspect.live/1` checks the compiled module.
  @type kind :: :live_view | :live_component | :component | :router | :other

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

  defmodule Entry do
    @moduledoc false
    @enforce_keys [:name, :file, :span]
    defstruct [
      :name,
      :file,
      :span,
      kind: :other,
      uses: [],
      aliases: %{},
      imports: [],
      embed_templates: [],
      functions: %{},
      components: %{},
      templates: [],
      live_routes: [],
      on_mount: []
    ]

    @type t :: %__MODULE__{
            name: module() | nil,
            file: Path.t(),
            span: Span.t(),
            kind: Soundcheck.Elixir.ModuleIndex.kind(),
            uses: [Soundcheck.Elixir.ModuleIndex.Use.t()],
            aliases: Scope.aliases(),
            imports: [module() | Macro.t()],
            embed_templates: [EmbedTemplates.t()],
            functions: %{{atom(), arity()} => [Soundcheck.Elixir.ModuleIndex.Clause.t()]},
            components: Component.components(),
            templates: [Template.t()],
            live_routes: [Router.LiveRoute.t()],
            on_mount: [Hook.t()]
          }
  end

  defmodule Clause do
    @moduledoc false
    @enforce_keys [:kind, :line, :column, :args, :guards, :body]
    defstruct [:kind, :line, :column, :args, :guards, :body]

    @type t :: %__MODULE__{
            kind: :def | :defp,
            line: pos_integer(),
            column: pos_integer(),
            args: [Macro.t()],
            guards: [Macro.t()],
            body: Macro.t()
          }
  end

  @type clause :: Clause.t()

  defmodule Use do
    @moduledoc false
    # One `use` call. `module` is the expanded alias, or the AST when the
    # target is not an alias.
    @enforce_keys [:module, :args, :line]
    defstruct [:module, :args, :line]

    @type t :: %__MODULE__{module: module() | Macro.t(), args: [Macro.t()], line: pos_integer()}
  end

  @doc "Every function clause `entry` defines, across all functions."
  @spec clauses(Entry.t()) :: [Clause.t()]
  def clauses(%Entry{functions: functions}), do: functions |> Map.values() |> List.flatten()

  @doc "Indexes every module `ast` defines, in source order."
  @spec modules(Macro.t(), String.t(), Path.t()) :: [Entry.t()]
  def modules(ast, source, file) do
    ast = Soundcheck.Columns.normalize_ast(ast, source)
    templates = Sigils.templates(ast, source, file)

    {scoped, _env} = Scope.scoped(ast, nil, Scope.root())

    scoped
    |> collect_scoped(nil, file, [])
    |> Enum.reverse()
    |> Enum.map(fn module ->
      %{module | templates: Enum.filter(templates, &owned_by?(&1, module.name))}
    end)
  end

  defp owned_by?(%Template{owner: {name, _fun}}, name) when not is_nil(name), do: true
  defp owned_by?(_template, _name), do: false

  # Nested modules inherit earlier aliases, including the alias their own
  # `defmodule` introduces.

  defp collect_scoped(scoped, parent, file, acc) do
    Enum.reduce(scoped, acc, fn {statement, env}, acc ->
      collect_modules(statement, parent, file, env, acc)
    end)
  end

  defp collect_modules({:defmodule, meta, [name, [{_do, body}]]}, parent, file, env, acc) do
    module_name = Scope.module_name(name, parent)
    {scoped, module_env} = Scope.scoped(body, module_name, env)
    module = index_module(module_name, meta, scoped, module_env, file)
    collect_scoped(scoped, module_name, file, [module | acc])
  end

  defp collect_modules({_form, _meta, args}, parent, file, env, acc) when is_list(args),
    do: collect_modules(args, parent, file, env, acc)

  defp collect_modules(list, parent, file, env, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_modules(&1, parent, file, env, &2))

  defp collect_modules({left, right}, parent, file, env, acc) do
    acc = collect_modules(left, parent, file, env, acc)
    collect_modules(right, parent, file, env, acc)
  end

  defp collect_modules(_leaf, _parent, _file, _env, acc), do: acc

  defp index_module(name, meta, scoped, env, file) do
    start = {meta[:line], meta[:column] || 1}
    stop = if meta[:end], do: {meta[:end][:line], meta[:end][:column] + 3}, else: start

    statements = Enum.map(scoped, fn {statement, _env} -> statement end)

    uses =
      for {{:use, meta, [target | args]}, env} <- scoped, do: use_call(target, args, meta, env)

    kind = kind(uses)
    {functions, components} = functions(statements)

    %Entry{
      name: name,
      file: file,
      span: Span.new(file, start, stop),
      kind: kind,
      uses: uses,
      aliases: Scope.aliases(env),
      imports: for({{:import, _, [target | _]}, env} <- scoped, do: Scope.expand_at(target, env)),
      embed_templates: EmbedTemplates.collect(statements),
      functions: functions,
      components: components,
      live_routes: if(kind == :router, do: Router.live_routes(statements), else: []),
      on_mount:
        if(kind == :router, do: Router.hooks(scoped, file), else: Hook.on_mount(scoped, file))
    }
  end

  # The kind the first recognized `use` suggests: a Phoenix module, or an
  # atom argument such as `use MyAppWeb, :live_view`.
  defp kind(uses) do
    Enum.find_value(uses, :other, fn
      %Use{module: module, args: [kind | _]} when is_atom(module) and is_atom(kind) ->
        Map.get(@kinds, module) || Map.get(@use_kinds, kind)

      %Use{module: module} when is_atom(module) ->
        Map.get(@kinds, module)

      _use ->
        nil
    end)
  end

  defp use_call(target, args, meta, env),
    do: %Use{module: Scope.expand_at(target, env), args: args, line: meta[:line]}

  # One fold reads every function head, so `attr` and `slot` declarations
  # attach to exactly the clauses the function index records. A statement
  # whose head the fold cannot read keeps the declarations pending.

  defp functions(statements) do
    initial = {%{}, %{}, Component.pending()}

    {functions, components, _pending} =
      Enum.reduce(statements, initial, fn statement, {functions, components, pending} = acc ->
        case Component.declare(statement, pending) do
          {:ok, pending} -> {functions, components, pending}
          :error -> add_function(statement, acc)
        end
      end)

    {Map.new(functions, fn {key, clauses} -> {key, Enum.reverse(clauses)} end), components}
  end

  defp add_function({kind, meta, [head | body]}, {functions, components, pending} = acc)
       when kind in [:def, :defp] do
    case head(head) do
      {name, args, guards} ->
        clause = %Clause{
          kind: kind,
          line: meta[:line],
          column: meta[:column],
          args: args,
          guards: guards,
          body: body_of(body)
        }

        functions = Map.update(functions, {name, length(args)}, [clause], &[clause | &1])
        {functions, Component.attach(components, name, pending), Component.pending()}

      nil ->
        acc
    end
  end

  defp add_function(_statement, acc), do: acc

  defp head({:when, _meta, [head | guards]}) do
    with {name, args, []} <- head(head), do: {name, args, guards}
  end

  defp head({name, _meta, args}) when is_atom(name) and is_list(args), do: {name, args, []}
  defp head({name, _meta, context}) when is_atom(name) and is_atom(context), do: {name, [], []}
  defp head(_head), do: nil

  defp body_of([[{_do, body} | _]]), do: body
  defp body_of(_body), do: nil
end
