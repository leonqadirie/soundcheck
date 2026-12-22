defmodule Soundcheck.Analysis.Hooks do
  @moduledoc false
  # Start at `new LiveSocket(...)` and follow relative imports one level.
  # Include local assignments like `Hooks.Chart = ...` on imported objects.
  # Unknown exports leave the registry open.
  #
  # The `phoenix-colocated/<app>` import registers colocated hooks. Qualify
  # `.Chart` with the template owner's module, just as LiveView does. A
  # `runtime` hook registers itself from the page and needs no import. Its
  # script holds a bare expression, so its events stay unknown.

  alias Soundcheck.Analysis.Events.Emitter
  alias Soundcheck.Graph
  alias Soundcheck.Heex.KeywordAttrs
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Template
  alias Soundcheck.Heex.Walker
  alias Soundcheck.JS.Extractor
  alias Soundcheck.JS.Extractor.Facts
  alias Soundcheck.JS.Extractor.Push
  alias Soundcheck.JS.ObjectNames
  alias Soundcheck.Span

  @js_extensions ["", ".js", ".ts", ".mjs", "/index.js", "/index.ts"]

  @type definition ::
          {:socket, Facts.t(), Extractor.ref()}
          | {:colocated, Template.t(), Facts.t()}

  defmodule Registry do
    @moduledoc false
    # Distinguish a missing `LiveSocket` from a socket with no hooks. `open`
    # explains which registrations we could not resolve.
    @enforce_keys [:socket?]
    defstruct [:socket?, names: %{}, open: [], files: %{}]

    @type t :: %__MODULE__{
            socket?: boolean(),
            names: %{String.t() => Soundcheck.Analysis.Hooks.definition()},
            open: [term()],
            files: %{Path.t() => Soundcheck.JS.Extractor.Facts.t()}
          }
  end

  @type registry :: Registry.t()

  defmodule Usage do
    @moduledoc false
    # A `phx-hook` attribute: the hook name, qualified for colocated hooks,
    # or `:dynamic` when the value is an expression.
    @enforce_keys [:name, :template, :span]
    defstruct [:name, :template, :span]

    @type t :: %__MODULE__{
            name: String.t() | :dynamic,
            template: Template.t(),
            span: Span.t()
          }
  end

  @type usage :: Usage.t()

  @type push_emitter :: {:ok, usage(), Emitter.t()} | {:unresolved, usage()}

  @doc """
  Streams each hook usage with its pushes, including dynamic event names.
  An unresolved definition yields one entry, while a known hook without
  pushes yields none.
  """
  @spec push_emitters(Graph.t()) :: Enumerable.t(push_emitter())
  def push_emitters(%Graph{} = graph) do
    registry = registry(graph)

    Stream.flat_map(usages(graph), &push_emitters(&1, registry))
  end

  defp push_emitters(usage, registry) do
    with {:ok, definition} <- Map.fetch(registry.names, usage.name),
         {:ok, %{pushes: pushes}} <- events(registry, definition) do
      for push <- pushes, do: {:ok, usage, push_emitter(push)}
    else
      _unresolved -> [{:unresolved, usage}]
    end
  end

  defp push_emitter(%Push{kind: :push_event} = push),
    do: %Emitter{event: push.event, target: :none, via: "pushEvent", span: push.span}

  defp push_emitter(%Push{kind: :push_event_to} = push),
    do: %Emitter{event: push.event, target: push.target, via: "pushEventTo", span: push.span}

  @doc "Builds the hook registry for the whole project."
  @spec registry(Graph.t()) :: registry()
  def registry(%Graph{js: js} = graph) do
    sockets = Enum.filter(js, &(&1.live_sockets != []))
    by_path = Map.new(js, &{Path.expand(&1.file), &1})
    {runtime, colocated} = colocated(graph)
    registry = %Registry{socket?: sockets != [], files: by_path, names: runtime}

    Enum.reduce(sockets, registry, fn facts, acc ->
      %ObjectNames{names: names, open: open} = ObjectNames.registry(facts)
      acc = add_names(acc, facts, names)
      Enum.reduce(open, acc, &resolve_open(&1, facts, &2, by_path, colocated))
    end)
  end

  @doc """
  Returns the events a hook of `registry` pushes and handles, or `:unknown`
  when its definition does not resolve to an object literal.
  """
  @spec events(registry(), definition()) ::
          {:ok, Extractor.hook_events()} | :unknown
  def events(%Registry{}, {:colocated, _template, facts}) do
    case facts.exports do
      %{default: {:object, id}} -> {:ok, Extractor.events_in(facts, id)}
      _other -> :unknown
    end
  end

  def events(%Registry{files: by_path}, {:socket, facts, ref}) do
    case object_of(facts, ref, by_path, 4) do
      {:ok, owner, id} -> {:ok, Extractor.events_in(owner, id)}
      :error -> :unknown
    end
  end

  @doc """
  Locates the registered hook `name` in JavaScript: its own object literal,
  else the `LiveSocket` call of the file that registers it. A hook from an
  imported file points at the object literal it resolves to, else at its
  export, else at the first `LiveSocket` call.
  """
  @spec definition_span(registry(), String.t(), {:socket, Facts.t(), Extractor.ref()}) :: Span.t()
  def definition_span(%Registry{}, _name, {:socket, facts, {:object, id}}),
    do: facts.objects[id].span

  def definition_span(%Registry{}, _name, {:socket, %{live_sockets: [socket | _]}, _ref}),
    do: socket.span

  def definition_span(%Registry{files: by_path}, name, {:socket, facts, ref}) do
    case {object_of(facts, ref, by_path, 4), facts.export_spans} do
      {{:ok, owner, id}, _exports} -> owner.objects[id].span
      {:error, %{^name => span}} -> span
      {:error, _exports} -> first_socket_span(by_path)
    end
  end

  defp first_socket_span(by_path) do
    sockets = for {_path, facts} <- Enum.sort(by_path), socket <- facts.live_sockets, do: socket
    hd(sockets).span
  end

  # Follows a ref through bindings and relative imports to an object literal,
  # at most `depth` hops.
  defp object_of(facts, {:object, id}, _by_path, _depth), do: {:ok, facts, id}
  defp object_of(_facts, _ref, _by_path, 0), do: :error

  defp object_of(facts, {:ident, name}, by_path, depth) do
    case {facts.bindings, facts.imports} do
      {%{^name => ref}, _imports} ->
        object_of(facts, ref, by_path, depth - 1)

      {_bindings, %{^name => {"." <> _ = source, imported}}} ->
        with {:ok, target} <- import_target(facts.file, source, by_path),
             {:ok, ref} <- Map.fetch(target.exports, imported) do
          object_of(target, ref, by_path, depth - 1)
        end

      _unresolved ->
        :error
    end
  end

  defp object_of(_facts, _ref, _by_path, _depth), do: :error

  @doc """
  Returns every event name the project's JavaScript listens for: literal
  `handleEvent` calls in hooks (colocated ones included) and `phx:` window
  listeners.
  """
  @spec listened_events(Graph.t(), registry()) :: MapSet.t(String.t())
  def listened_events(%Graph{js: js}, registry) do
    colocated = for {_name, {:colocated, _template, facts}} <- registry.names, do: facts

    for facts <- js ++ colocated,
        event <-
          Enum.map(facts.handles, & &1.event) ++
            Enum.map(facts.window_listeners, &{:literal, &1.event}),
        {:literal, name} <- [event],
        into: MapSet.new(),
        do: name
  end

  @doc """
  Returns every `phx-hook` reference in the project's templates, keyword
  attributes (`tag(:span, phx_hook: "Clock")`) included.
  """
  @spec usages(Graph.t()) :: [usage()]
  def usages(%Graph{templates: templates}) do
    for template <- templates,
        %Node.Element{attrs: attrs} <-
          Walker.elements(template.root) ++ KeywordAttrs.elements(template.root),
        %Node.Attr{name: "phx-hook"} = attr <- attrs do
      usage(template, attr)
    end
  end

  defp usage(template, %Node.Attr{value: {:string, name, _delimiter, span}}),
    do: %Usage{name: qualify(name, template), template: template, span: span}

  defp usage(template, %Node.Attr{span: span}),
    do: %Usage{name: :dynamic, template: template, span: span}

  defp qualify("." <> rest, %Template{owner: {module, _fun}}), do: "#{inspect(module)}.#{rest}"
  defp qualify(name, _template), do: name

  defp add_names(acc, facts, names) do
    definitions = Map.new(names, fn {name, ref} -> {name, {:socket, facts, ref}} end)
    %{acc | names: Map.merge(acc.names, definitions)}
  end

  defp resolve_open(
         {:import, "phoenix-colocated/" <> _app, _imported},
         _facts,
         acc,
         _by_path,
         colocated
       ), do: %{acc | names: Map.merge(acc.names, colocated)}

  defp resolve_open(
         {:import, "." <> _ = source, imported} = reason,
         facts,
         acc,
         by_path,
         _colocated
       ) do
    with {:ok, target} <- import_target(facts.file, source, by_path),
         {:ok, %ObjectNames{names: names, open: open}} <- imported_names(target, imported) do
      acc = add_names(acc, target, names)
      add_open(acc, open)
    else
      _unresolved -> add_open(acc, [reason])
    end
  end

  defp resolve_open(reason, _facts, acc, _by_path, _colocated), do: add_open(acc, [reason])

  defp add_open(acc, open), do: %{acc | open: Enum.uniq(acc.open ++ open)}

  # `import * as X` binds every named export; any other import binds the
  # object one export refers to.
  defp imported_names(target, :namespace), do: {:ok, ObjectNames.namespace(target)}

  defp imported_names(target, imported) do
    with {:ok, ref} <- Map.fetch(target.exports, imported),
         do: {:ok, ObjectNames.resolve(target, ref)}
  end

  defp import_target(importer, source, by_path) do
    base = importer |> Path.dirname() |> Path.join(source) |> Path.expand()

    Enum.find_value(@js_extensions, :error, fn extension ->
      case Map.fetch(by_path, base <> extension) do
        {:ok, facts} -> {:ok, facts}
        :error -> nil
      end
    end)
  end

  # The `runtime` hooks and the ones the JavaScript bundle imports.
  defp colocated(%Graph{templates: templates}) do
    hooks =
      for %Template{owner: {module, _fun}} = template <- templates,
          %Node.Element{tag: "script"} = script <- Walker.elements(template.root),
          colocated_hook?(script),
          {:ok, name} <- [colocated_name(script)] do
        definition = {:colocated, template, script_facts(template, script)}

        {Enum.any?(script.attrs, &(&1.name == "runtime")),
         {"#{inspect(module)}.#{name}", definition}}
      end

    {Map.new(for {true, hook} <- hooks, do: hook), Map.new(for {false, hook} <- hooks, do: hook)}
  end

  defp colocated_hook?(%Node.Element{attrs: attrs}) do
    Enum.any?(attrs, fn
      %Node.Attr{name: ":type", value: {:expr, {:__aliases__, _, segments}, _source, _span}} ->
        segments in [[:ColocatedHook], [:Phoenix, :LiveView, :ColocatedHook]]

      _attr ->
        false
    end)
  end

  defp colocated_name(%Node.Element{attrs: attrs}) do
    case Enum.find(attrs, &(&1.name == "name")) do
      %Node.Attr{value: {:string, "." <> name, _delimiter, _span}} -> {:ok, name}
      _other -> :error
    end
  end

  # Anchor colocated hook findings at the defining `<script>` tag.
  defp script_facts(%Template{file: file}, %Node.Element{children: children, open_span: span}) do
    source =
      Enum.map_join(children, fn
        %Node.Text{value: value} -> value
        _expression -> ""
      end)

    Extractor.extract(source, file: file, position: fn _offset -> span.start end)
  end
end
