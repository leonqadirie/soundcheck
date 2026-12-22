defmodule Soundcheck.Config do
  @moduledoc false
  # Evaluate `.credo.exs` as Credo does. The standalone task needs the
  # rules the config enables or disables, their params, and the plugin's
  # `paths` and `js_paths`. `Soundcheck.Rules` recognizes the Credo check
  # of each rule; other checks in the config are Credo's business.

  alias Soundcheck.Rules

  defstruct rules: %{}, plugin: []

  @type t :: %__MODULE__{rules: %{module() => keyword() | false}, plugin: keyword()}

  @doc """
  Reads the config named `name` from `path`. Returns `{:error, :no_file}`
  when `path` is not a file and `{:error, :no_config}` when it has no
  config of that name; the caller decides whether that means defaults.
  """
  @spec read(Path.t(), String.t()) :: {:ok, t()} | {:error, :no_file | :no_config}
  def read(path \\ ".credo.exs", name \\ "default") do
    if File.regular?(path) do
      {data, _binding} = Code.eval_file(path)
      from_data(data, name)
    else
      {:error, :no_file}
    end
  end

  @doc "Extracts soundcheck's settings from evaluated `.credo.exs` data."
  @spec from_data(term(), String.t()) :: {:ok, t()} | {:error, :no_config}
  def from_data(%{configs: configs}, name) when is_list(configs) do
    case Enum.find(configs, &(Map.get(&1, :name) == name)) do
      nil ->
        {:error, :no_config}

      config ->
        {:ok,
         %__MODULE__{
           rules: rules(Map.get(config, :checks)),
           plugin: plugin(Map.get(config, :plugins, []))
         }}
    end
  end

  def from_data(_data, _name), do: {:error, :no_config}

  @doc """
  Selects the rules to run: the defaults, plus rules the config enables,
  minus rules it disables.
  """
  @spec selected(t(), [module()]) :: [module()]
  def selected(%__MODULE__{rules: rules}, defaults) do
    enabled = for {rule, params} <- rules, params != false, do: rule
    disabled = for {rule, false} <- rules, do: rule
    Enum.uniq(defaults ++ enabled) -- disabled
  end

  @doc "The params the config sets for `rule`, or `[]`."
  @spec params(t(), module()) :: keyword()
  def params(%__MODULE__{rules: rules}, rule) do
    case Map.get(rules, rule) do
      params when is_list(params) -> params
      _unset_or_disabled -> []
    end
  end

  defp rules(list) when is_list(list), do: rule_entries(list)

  defp rules(%{} = map) do
    disabled = for entry <- Map.get(map, :disabled, []), do: {elem(entry, 0), false}
    rule_entries(Map.get(map, :enabled, []) ++ Map.get(map, :extra, []) ++ disabled)
  end

  defp rules(_none), do: %{}

  # Credo reads `{Check}` as `{Check, []}`.
  defp rule_entries(entries) do
    for entry <- entries,
        {check, params} = if(tuple_size(entry) == 1, do: {elem(entry, 0), []}, else: entry),
        rule = Rules.from_credo_check(check),
        into: %{},
        do: {rule, params}
  end

  defp plugin(plugins) do
    Enum.find_value(plugins, [], fn
      {Soundcheck, params} when is_list(params) -> params
      _other -> nil
    end)
  end
end
