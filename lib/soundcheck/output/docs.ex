defmodule Soundcheck.Output.Docs do
  @moduledoc false
  # Where a check's documentation lives on hexdocs. The URL names the
  # running soundcheck version, so it shows the check as this release
  # ships it, also after a later release renames or removes the check.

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
