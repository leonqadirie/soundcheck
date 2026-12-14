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
