defmodule Soundcheck.Rules.Assigns.AssignSetOnlyWhenConnected do
  use Soundcheck.Rule,
    id: "SC0202",
    name: "AssignSetOnlyWhenConnected",
    base_priority: :high,
    category: :warning,
    confidence: :high,
    tier: :semantic,
    needs: [:live_modules, :routes],
    default: true,
    summary:
      "Template reads of assigns `mount/3` sets only when connected, which crash the first, disconnected render",
    explanations: [
      check: """
      Flags template reads of assigns that `mount/3` sets only when
      `connected?(socket)` is true. LiveView renders every page twice: first
      over HTTP, disconnected, then over the websocket. The disconnected
      render raises `KeyError` on the missing assign, so the page never
      loads.

      Before:

          def mount(_params, _session, socket) do
            if connected?(socket),
              do: {:ok, assign(socket, :stats, Stats.load())},
              else: {:ok, socket}
          end

          def render(assigns), do: ~H"<p>{@stats.total}</p>"

      After:

          def mount(_params, _session, socket) do
            stats = if connected?(socket), do: Stats.load(), else: nil
            {:ok, assign(socket, :stats, stats)}
          end

          def render(assigns), do: ~H"<p :if={@stats}>{@stats.total}</p>"

      The check interprets `mount/3` once per context, following
      `if connected?(socket)`, its negations, and compounds such as
      `connected?(socket) and enabled?()`. Keys that `handle_params/3`
      or an `on_mount` hook assigns are never reported, because both run on
      the disconnected render too. When the disconnected path passes the
      socket to a function soundcheck does not model, the check makes no
      claim. When `handle_params/3` does, or an `on_mount` hook cannot be
      read, findings are unverifiable. So are findings where every read sits
      inside a condition, loop or slot (`<p :if={@ready}>{@stats}</p>`),
      because the disconnected render may never reach it.
      """,
      params: [
        strict: "Report unverifiable findings too."
      ]
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Analysis.Assigns
  alias Soundcheck.Analysis.Components
  alias Soundcheck.Analysis.MountHooks
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Links
  alias Soundcheck.Heex.Reads
  alias Soundcheck.Rules.Helpers

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, links, _params) do
    route_hooks = Links.route_hooks(links)

    for {entry, :view} <- Links.live_modules(links),
        {candidates, resolution} <- [candidates(entry, route_hooks)],
        MapSet.size(candidates) > 0,
        template <- Components.render_templates(graph, entry.name),
        {:ok, render_keys} <- [Assigns.render_keys(graph, template)],
        {read, certain?} <- reads(template),
        MapSet.member?(candidates, read.key),
        not MapSet.member?(render_keys, read.key) do
      Diagnostic.new(
        __MODULE__,
        read.span,
        message(read.key, certain?),
        anchor: Anchors.for_template(graph, template, read.span),
        resolution:
          if(resolution == :resolved and not certain?,
            do: {:unverifiable, :guarded},
            else: resolution
          )
      )
    end
  end

  # One read of each key, preferring one that every render reaches.
  defp reads(template) do
    certain = Reads.unconditional(template)

    (Enum.map(certain, &{&1, true}) ++ Enum.map(Reads.assigns(template), &{&1, false}))
    |> Enum.uniq_by(fn {read, _certain?} -> read.key end)
  end

  defp message(key, true) do
    "`@#{key}` is read in `render/1`, but `mount/3` assigns `:#{key}` only when " <>
      "`connected?(socket)` is true: the first, disconnected render raises KeyError."
  end

  defp message(key, false) do
    "`@#{key}` is read inside a condition in `render/1`, but `mount/3` assigns `:#{key}` only " <>
      "when `connected?(socket)` is true: the first, disconnected render raises KeyError if " <>
      "it reaches the read."
  end

  # Ignore disconnected mounts that always navigate away. A mount hook or
  # `handle_params/3` can still supply a key before render.
  defp candidates(entry, route_hooks) do
    mount = Helpers.clauses(entry, :mount, 3)
    connected = Assigns.mount(mount, true)
    disconnected = Assigns.mount(mount, false)

    if disconnected.open? or disconnected.halted? do
      {MapSet.new(), :resolved}
    else
      params = Assigns.any_path(Helpers.clauses(entry, :handle_params, 3))
      {hook_keys, hooks_known?} = MountHooks.keys(entry.name, route_hooks)

      keys =
        connected.may
        |> MapSet.difference(disconnected.may)
        |> MapSet.difference(params.may)
        |> MapSet.difference(hook_keys)

      {keys, Helpers.mount_resolution(params, hooks_known?)}
    end
  end
end
