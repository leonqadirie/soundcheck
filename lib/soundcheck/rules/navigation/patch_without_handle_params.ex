defmodule Soundcheck.Rules.Navigation.PatchWithoutHandleParams do
  use Soundcheck.Rule,
    id: "SC0703",
    name: "PatchWithoutHandleParams",
    base_priority: :high,
    category: :warning,
    confidence: :high,
    tier: :semantic,
    needs: [:live_modules, :routes, :live_hosts],
    default: true,
    summary:
      "`push_patch`, `<.link patch>`, and `JS.patch` back to a LiveView without a `handle_params/3` callback or hook",
    explanations: [
      check: ~S"""
      Flags `push_patch`, `<.link patch={...}>`, and `JS.patch` in a
      LiveView that defines no `handle_params/3`, when the path routes back
      to that LiveView. A patch keeps the LiveView and passes it the new
      URL. LiveView raises `RuntimeError` if neither a `handle_params/3`
      callback nor a `handle_params` hook handles the patch.

      Before:

          # MyAppWeb.PostLive.Index defines mount/3 and render/1 only
          {:noreply, push_patch(socket, to: ~p"/posts?page=#{page}")}

      After:

          def handle_params(params, _uri, socket),
            do: {:noreply, assign(socket, :page, params["page"] || "1")}

      Paths resolve to routes as in `PatchToForeignLiveView` (SC0701); a
      patch whose routes all render another LiveView never reaches this
      LiveView's `handle_params/3`, and a path the check cannot resolve is
      skipped. A `handle_params/3` injected by a `use` macro counts, because
      the check reads the compiled module. The finding is unverifiable when
      the LiveView or one of its `on_mount` hooks attaches a `handle_params`
      hook with `attach_hook/4`. Any attached hook prevents the error,
      even one that returns `{:cont, socket}`.

      A routed LiveView that names the calling LiveView in its code counts
      as its host: it may delegate its callbacks to it or nest it with
      `live_render`, and LiveView then calls the host's `handle_params/3`.
      The check also flags a `push_patch` when a host renders a matching
      route and no LiveView that renders one defines `handle_params/3`.
      A `handle_params` hook on one of them makes that finding unverifiable
      too.
      """,
      params: [
        strict: "Report unverifiable findings too."
      ]
    ]

  alias Soundcheck.Analysis.AttachHooks
  alias Soundcheck.Analysis.Navigation
  alias Soundcheck.Analysis.Routes
  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Links
  alias Soundcheck.Graph.LiveHosts

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, links, _params) do
    routes = Links.routes(links)
    views = Links.live_modules(links)

    index = Routes.index(routes)
    route_hooks = Links.route_hooks(links)

    own(views, graph, route_hooks, index) ++
      hosted(views, graph, route_hooks, index, Links.live_hosts(links))
  end

  defp own(views, graph, route_hooks, index) do
    for {entry, :view} <- views,
        not handle_params?(entry.name),
        {path, span, anchor} <- Navigation.targets(graph, entry, :patch),
        {:ok, segments} <- [Routes.segments(path)],
        Enum.any?(Routes.matching(index, segments), &(&1.live_view == entry.name)) do
      Diagnostic.new(
        __MODULE__,
        span,
        "This patch returns to `#{inspect(entry.name)}`, which defines no " <>
          "`handle_params/3`. Without a `handle_params` hook, LiveView raises. " <>
          "Define `handle_params/3` or navigate instead.",
        anchor: anchor,
        resolution: hook_resolution([entry.name], route_hooks)
      )
    end
  end

  # A server patch fails under every possible root if no matching view
  # handles params: other roots reject the route itself. A client patch can
  # navigate instead, so this reasoning holds only on the server.
  defp hosted(views, graph, route_hooks, index, hosts) do
    for {entry, :view} <- views,
        named = LiveHosts.hosts(hosts, entry.name),
        named != [],
        {path, span, anchor} <- Navigation.targets(graph, entry, :patch, [:server]),
        {:ok, segments} <- [Routes.segments(path)],
        [_ | _] = candidates <- [Routes.matching(index, segments)],
        targets = candidates |> Enum.map(& &1.live_view) |> Enum.uniq(),
        entry.name not in targets,
        [_ | _] = rendering <- [Enum.filter(named, &(&1 in targets))],
        not Enum.any?(targets, &handle_params?/1) do
      Diagnostic.new(
        __MODULE__,
        span,
        "This patch from `#{inspect(entry.name)}` goes to a route rendered by " <>
          "#{Enum.map_join(rendering, " or ", &"`#{inspect(&1)}`")}, which names it and " <>
          "defines no `handle_params/3`. Without a `handle_params` hook, LiveView raises. " <>
          "Define `handle_params/3` there or navigate instead.",
        anchor: anchor,
        resolution: hook_resolution(targets, route_hooks)
      )
    end
  end

  # LiveView raises only when the view has neither the callback nor any
  # `handle_params` hook, so an attached hook may make the patch valid.
  defp hook_resolution(modules, route_hooks) do
    case Enum.flat_map(modules, &AttachHooks.reasons(&1, :handle_params, route_hooks)) do
      [] -> :resolved
      [reason | _] -> {:unverifiable, reason}
    end
  end

  # Give an unreadable module the benefit of the doubt: it may define the
  # callback.
  defp handle_params?(module) do
    case Introspect.functions(module) do
      {:ok, functions} -> {:handle_params, 3} in functions
      {:error, :not_loadable} -> true
    end
  end
end
