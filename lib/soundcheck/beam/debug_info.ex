defmodule Soundcheck.Beam.DebugInfo do
  @moduledoc false
  # Erlang documents `:debug_info_v1`, but the Elixir backend's `:elixir_v1`
  # payload is private. Clause metadata gives a line without a column.
  #
  # ETS copies the full expanded tree on read. Cache smaller derived facts
  # too when several checks need them.

  alias Soundcheck.Once

  @type clause ::
          {meta :: keyword(), args :: [Macro.t()], guards :: [Macro.t()], body :: Macro.t()}
  @type definition ::
          {{name :: atom(), arity()}, :def | :defp | :defmacro | :defmacrop, keyword(),
           [clause()]}

  defmodule Info do
    @moduledoc false
    @enforce_keys [:file, :definitions]
    defstruct [:file, :definitions]

    @type t :: %__MODULE__{
            file: Path.t(),
            definitions: [Soundcheck.Beam.DebugInfo.definition()]
          }
  end

  @type info :: Info.t()
  @type error :: :not_loadable | :no_debug_info

  @doc "Returns the module's source file and expanded definitions."
  @spec definitions(module()) :: {:ok, info()} | {:error, error()}
  def definitions(module) when is_atom(module),
    do: Once.run({__MODULE__, module}, fn -> read(module) end)

  @doc """
  Returns the clauses of `name/arity`, or `{:ok, []}` when the module
  defines no such function.
  """
  @spec clauses(module(), atom(), arity()) :: {:ok, [clause()]} | {:error, error()}
  def clauses(module, name, arity) do
    with {:ok, %Info{definitions: definitions}} <- definitions(module) do
      {:ok,
       Enum.find_value(definitions, [], fn
         {{^name, ^arity}, _kind, _meta, clauses} -> clauses
         _definition -> nil
       end)}
    end
  end

  @doc "The clause bodies of expanded `definitions`."
  @spec bodies([definition()]) :: [Macro.t()]
  def bodies(definitions) do
    for {_name_arity, _kind, _meta, clauses} <- definitions,
        {_meta, _args, _guards, body} <- clauses,
        do: body
  end

  @doc """
  The `{module, {name, arity}}` a call or capture node names, with `module`
  for local ones, or `nil`. Anonymous captures such as `&foo(&1)` give
  `nil`; walks should stop at named captures, whose inner AST also
  matches as a call.
  """
  @spec reference(Macro.t(), module()) :: {module(), {atom(), arity()}} | nil
  def reference({:&, _, [{:/, _, [{name, _, context}, arity]}]}, module)
      when is_atom(name) and is_atom(context) and is_integer(arity), do: {module, {name, arity}}

  def reference({:&, _, [{:/, _, [{{:., _, [target, name]}, _, []}, arity]}]}, _module)
      when is_atom(target) and is_atom(name) and is_integer(arity), do: {target, {name, arity}}

  def reference({:&, _, _}, _module), do: nil

  def reference({{:., _, [target, name]}, _, args}, _module)
      when is_atom(target) and is_atom(name) and is_list(args), do: {target, {name, length(args)}}

  def reference({name, _, args}, module) when is_atom(name) and is_list(args),
    do: {module, {name, length(args)}}

  def reference(_node, _module), do: nil

  defp read(module) do
    with {:module, ^module} <- Code.ensure_loaded(module),
         {^module, binary, _path} <- :code.get_object_code(module) do
      decode(module, binary)
    else
      _ -> {:error, :not_loadable}
    end
  end

  defp decode(module, binary) do
    with {:ok, {^module, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(binary, [:debug_info]),
         {:ok, %{definitions: definitions, file: file}} <-
           backend.debug_info(:elixir_v1, module, data, []) do
      {:ok, %Info{file: file, definitions: definitions}}
    else
      _ -> {:error, :no_debug_info}
    end
  end
end
