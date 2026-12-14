defmodule Soundcheck.Output.Docs do
  @moduledoc false
  # Link to the installed version on HexDocs. A later release may rename or
  # remove the check.

  @root "https://hexdocs.pm/soundcheck"

  @spec root() :: String.t()
  def root, do: @root

  @doc "The hexdocs page of `check`, for the running soundcheck version."
  @spec url(module()) :: String.t()
  def url(check) do
    case version() do
      nil -> "#{@root}/#{inspect(check)}.html"
      version -> "#{@root}/#{version}/#{inspect(check)}.html"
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
