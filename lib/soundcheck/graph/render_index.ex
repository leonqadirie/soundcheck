defmodule Soundcheck.Graph.RenderIndex do
  @moduledoc false

  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Template

  @type callee :: {:function, module(), atom()} | {:live_component, module()}
  @type delegators :: %{callee() => [{module(), atom()}]}

  @typedoc "A call site: the calling template and the component element."
  @type site :: {Template.t(), Node.Element.t()}

  @typedoc """
  A stored call site, `{module, fun, template, element}`: the calling
  template's position among the templates `module.fun` owns, and the
  element's position among that template's component elements, both in
  source order.
  """
  @type site_ref :: {module(), atom(), non_neg_integer(), non_neg_integer()}

  # How templates reach one another: component call sites by callee, and
  # the functions that hand each callee their assigns whole.
  @enforce_keys [:sites, :delegators]
  defstruct [:sites, :delegators]

  @type t :: t(site())

  @typedoc "The compact index with references to call sites."
  @type stored :: t(site_ref())

  @type t(site) :: %__MODULE__{
          sites: %{callee() => [site]},
          delegators: delegators()
        }
end
