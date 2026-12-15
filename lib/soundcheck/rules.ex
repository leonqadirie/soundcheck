defmodule Soundcheck.Rules do
  @moduledoc false
  # The catalog of soundcheck's rules, ordered by id. Rule selection, the
  # README table, `.credo.exs` recognition, suppression selectors, reports
  # and the generated Credo checks all read it, so adding a rule means
  # adding it here.
  #
  # Rule.Config passes the catalog's selectors to SC001 so the rule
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
    Soundcheck.Rules.Streams.StreamContainerWithoutPhxUpdate,
    Soundcheck.Rules.Streams.StreamChildWithoutId,
    Soundcheck.Rules.Streams.StreamConsumedOutsideFor,
    Soundcheck.Rules.Streams.StreamCandidate,
    Soundcheck.Rules.Streams.TemporaryAssignCandidate,
    Soundcheck.Rules.Templates.ExpensiveCallInTemplate,
    Soundcheck.Rules.Streams.UndefinedStream,
    Soundcheck.Rules.Components.InvalidLiveComponent,
    Soundcheck.Rules.Components.InvalidLiveRender,
    Soundcheck.Rules.Components.LiteralLiveComponentIdInLoop,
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
    Soundcheck.Rules.Hooks.HookWithoutId
  ]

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

  @doc "The selectors a suppression may name a rule by: its id and its short name."
  @spec selectors() :: [String.t()]
  def selectors, do: Enum.map(@rules, & &1.id()) ++ Enum.map(@rules, & &1.name())
end
