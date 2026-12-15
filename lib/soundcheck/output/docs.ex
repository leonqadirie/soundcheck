defmodule Soundcheck.Output.Docs do
  @moduledoc false
  # Link to the installed version on HexDocs. A later release may rename or
  # remove the rule. A rule's page is its Credo check's module page, which
  # carries the rule's explanation and params.

  alias Soundcheck.Rules

  @root "https://hexdocs.pm/soundcheck"

  @spec root() :: String.t()
  def root, do: @root

  @doc "The HexDocs page of `rule`, for the running soundcheck version."
  @spec url(module()) :: String.t()
  def url(rule) do
    page = inspect(Rules.credo_check(rule))

    case version() do
      nil -> "#{@root}/#{page}.html"
      version -> "#{@root}/#{version}/#{page}.html"
    end
  end

  @doc "The running soundcheck version, or `nil` outside a built application."
  @spec version() :: String.t() | nil
  def version do
    case Application.spec(:soundcheck, :vsn) do
      nil -> nil
      vsn -> to_string(vsn)
    end
  end
end
