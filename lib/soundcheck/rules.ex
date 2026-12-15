defmodule Soundcheck.Rules do
  @moduledoc false
  # The catalog of soundcheck's rules, ordered by id. Rule selection, the
  # README table, `.credo.exs` recognition, suppression selectors, reports
  # and the generated Credo checks all read it, so adding a rule means
  # adding it here.
  #
  # Rule.Config passes the catalog's selectors to SC0001 so the rule
  # doesn't need to depend on the catalog that lists it.

  @rules [
    Soundcheck.Rules.Meta.Configuration,
    Soundcheck.Rules.Meta.InvalidSuppression,
    Soundcheck.Rules.Events.UnhandledEvent,
    Soundcheck.Rules.Events.UnusedEventHandler,
    Soundcheck.Rules.Events.UnhandledHookEvent,
    Soundcheck.Rules.Events.UnhandledAsyncResult,
    Soundcheck.Rules.Events.FormFieldMismatch,
    Soundcheck.Rules.Events.UnhandledServerPushEvent,
    Soundcheck.Rules.Events.UnhandledInfoMessage,
    Soundcheck.Rules.Events.EventPayloadMismatch,
    Soundcheck.Rules.Assigns.PossiblyUnsetAssign,
    Soundcheck.Rules.Assigns.AssignSetOnlyWhenConnected,
    Soundcheck.Rules.Assigns.UndeclaredComponentAttr,
    Soundcheck.Rules.Assigns.OptionalAttrWithoutDefault,
    Soundcheck.Rules.Assigns.UnreadAssign,
    Soundcheck.Rules.Assigns.AsyncAssignFieldRead,
    Soundcheck.Rules.Templates.BareAssignsInTemplate,
    Soundcheck.Rules.Templates.AssignsDotAccess,
    Soundcheck.Rules.Templates.TemplateBoundVariable,
    Soundcheck.Rules.Templates.ExpensiveCallInTemplate,
    Soundcheck.Rules.Security.UnscopedLookupByClientParam,
    Soundcheck.Rules.Security.LiveRouteWithoutAuthHook,
    Soundcheck.Rules.Mount.UnguardedSubscribe,
    Soundcheck.Rules.Mount.ExpensiveMountWork,
    Soundcheck.Rules.Mount.UndefinedMountHook,
    Soundcheck.Rules.Callbacks.SubscribedWithoutHandleInfo,
    Soundcheck.Rules.Callbacks.BlockingCallInHandler,
    Soundcheck.Rules.Callbacks.CrashingMatchInCallback,
    Soundcheck.Rules.Callbacks.LiveViewCallbackInComponent,
    Soundcheck.Rules.Callbacks.InvalidSendUpdate,
    Soundcheck.Rules.Navigation.PatchToForeignLiveView,
    Soundcheck.Rules.Navigation.NavigateAcrossLiveSession,
    Soundcheck.Rules.Navigation.PatchWithoutHandleParams,
    Soundcheck.Rules.Forms.FormForChangeset,
    Soundcheck.Rules.Forms.ChangeWithoutDebounce,
    Soundcheck.Rules.Forms.FormWithoutRecovery,
    Soundcheck.Rules.Forms.UndefinedUpload,
    Soundcheck.Rules.Accessibility.ClickOnNonInteractiveElement,
    Soundcheck.Rules.Hooks.UndefinedHook,
    Soundcheck.Rules.Hooks.UnusedHook,
    Soundcheck.Rules.Hooks.HookWithoutId,
    Soundcheck.Rules.Streams.StreamContainerWithoutPhxUpdate,
    Soundcheck.Rules.Streams.StreamChildWithoutId,
    Soundcheck.Rules.Streams.StreamConsumedOutsideFor,
    Soundcheck.Rules.Streams.StreamCandidate,
    Soundcheck.Rules.Streams.TemporaryAssignCandidate,
    Soundcheck.Rules.Streams.UndefinedStream,
    Soundcheck.Rules.Components.InvalidLiveComponent,
    Soundcheck.Rules.Components.InvalidLiveRender,
    Soundcheck.Rules.Components.LiteralLiveComponentIdInLoop
  ]

  # The ids rules had before each domain got its own four-digit family,
  # and the selectors that replace them. SC10xx kept its ids; SC3xx split
  # into templates, streams and components.
  @former_ids %{
    "SC000" => ["SC0000"],
    "SC001" => ["SC0001"],
    "SC101" => ["SC0101"],
    "SC102" => ["SC0102"],
    "SC103" => ["SC0103"],
    "SC104" => ["SC0104"],
    "SC105" => ["SC0105"],
    "SC106" => ["SC0106"],
    "SC107" => ["SC0107"],
    "SC108" => ["SC0108"],
    "SC201" => ["SC0201"],
    "SC202" => ["SC0202"],
    "SC203" => ["SC0203"],
    "SC204" => ["SC0204"],
    "SC205" => ["SC0205"],
    "SC206" => ["SC0206"],
    "SC301" => ["SC0301"],
    "SC302" => ["SC0302"],
    "SC303" => ["SC0303"],
    "SC309" => ["SC0304"],
    "SC304" => ["SC1101"],
    "SC305" => ["SC1102"],
    "SC306" => ["SC1103"],
    "SC307" => ["SC1104"],
    "SC308" => ["SC1105"],
    "SC310" => ["SC1106"],
    "SC311" => ["SC1201"],
    "SC312" => ["SC1202"],
    "SC313" => ["SC1203"],
    "SC401" => ["SC0401"],
    "SC402" => ["SC0402"],
    "SC501" => ["SC0501"],
    "SC502" => ["SC0502"],
    "SC503" => ["SC0503"],
    "SC601" => ["SC0601"],
    "SC602" => ["SC0602"],
    "SC603" => ["SC0603"],
    "SC604" => ["SC0604"],
    "SC605" => ["SC0605"],
    "SC701" => ["SC0701"],
    "SC702" => ["SC0702"],
    "SC703" => ["SC0703"],
    "SC801" => ["SC0801"],
    "SC802" => ["SC0802"],
    "SC803" => ["SC0803"],
    "SC804" => ["SC0804"],
    "SC901" => ["SC0901"],
    "SC1xx" => ["SC01xx"],
    "SC2xx" => ["SC02xx"],
    "SC3xx" => ["SC03xx", "SC11xx", "SC12xx"],
    "SC4xx" => ["SC04xx"],
    "SC5xx" => ["SC05xx"],
    "SC6xx" => ["SC06xx"],
    "SC7xx" => ["SC07xx"],
    "SC8xx" => ["SC08xx"],
    "SC9xx" => ["SC09xx"]
  }

  @doc "Every rule, ordered by id."
  @spec all() :: [module()]
  def all, do: @rules

  @doc "The rules that run by default."
  @spec defaults() :: [module()]
  def defaults, do: Enum.filter(@rules, & &1.default?())

  @doc "The rules among `ids`, and the ids no rule has."
  @spec fetch_ids([String.t()]) :: {[module()], unknown :: [String.t()]}
  def fetch_ids(ids) do
    selected = Enum.filter(@rules, &(&1.id() in ids))
    {selected, Enum.uniq(ids) -- Enum.map(selected, & &1.id())}
  end

  @doc """
  The module Credo runs `rule` as, which users name in `.credo.exs` and
  whose HexDocs page documents the rule: `Soundcheck.Check.<Category>.<Name>`.
  """
  @spec credo_check(module()) :: module()
  def credo_check(rule),
    do:
      Module.concat([
        Soundcheck.Check,
        Macro.camelize(Atom.to_string(rule.category())),
        rule.name()
      ])

  @doc "The rule whose Credo check is `module`, or `nil` for any other module."
  @spec from_credo_check(term()) :: module() | nil
  def from_credo_check(module) when is_atom(module),
    do: Enum.find(@rules, &(credo_check(&1) == module))

  def from_credo_check(_module), do: nil

  @doc "Former ids and wildcards, each with the selectors that replace it."
  @spec former_ids() :: %{String.t() => [String.t()]}
  def former_ids, do: @former_ids

  @doc "The selectors a suppression may name a rule by: its id and its short name."
  @spec selectors() :: [String.t()]
  def selectors, do: Enum.map(@rules, & &1.id()) ++ Enum.map(@rules, & &1.name())
end
