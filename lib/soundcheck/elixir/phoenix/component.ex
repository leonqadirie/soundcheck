defmodule Soundcheck.Elixir.Phoenix.Component do
  @moduledoc false
  # Phoenix.Component attaches pending `attr` and `slot` declarations to
  # the next `def` or `defp`. ModuleIndex owns the fold over statements and
  # the reading of function heads; this module reads declarations and
  # attaches them to the function name the fold recognized.

  defmodule Declaration do
    @moduledoc false
    @enforce_keys [:name, :line, :type, :opts]
    defstruct [:name, :line, :type, :opts]

    @type t :: %__MODULE__{
            name: atom(),
            line: pos_integer(),
            type: atom() | Macro.t() | nil,
            opts: keyword() | Macro.t()
          }
  end

  defmodule Declarations do
    @moduledoc false
    # `line` marks the first declaration and stays nil until we see one.
    # While pending, `attrs` and `slots` hold declarations newest first.
    defstruct attrs: [], slots: [], line: nil

    @type t :: %__MODULE__{
            attrs: [Soundcheck.Elixir.Phoenix.Component.Declaration.t()],
            slots: [Soundcheck.Elixir.Phoenix.Component.Declaration.t()],
            line: pos_integer() | nil
          }
  end

  @type components :: %{atom() => Declarations.t()}

  @doc "No pending declarations."
  @spec pending() :: Declarations.t()
  def pending, do: %Declarations{}

  @doc """
  Adds `statement` to `pending` when it is an `attr` or `slot` call with a
  literal name. Returns `:error` for every other statement.
  """
  @spec declare(Macro.t(), Declarations.t()) :: {:ok, Declarations.t()} | :error
  def declare({:attr, meta, [name | rest]}, pending) when is_atom(name) do
    declaration = declaration(name, meta, rest)
    {:ok, %{pending | attrs: [declaration | pending.attrs], line: pending.line || meta[:line]}}
  end

  def declare({:slot, meta, [name | rest]}, pending) when is_atom(name) do
    declaration = declaration(name, meta, rest)
    {:ok, %{pending | slots: [declaration | pending.slots], line: pending.line || meta[:line]}}
  end

  def declare(_statement, _pending), do: :error

  @doc """
  Attaches `pending` to the function `name` in source order, unless
  nothing is pending or an earlier clause of `name` already claimed
  declarations.
  """
  @spec attach(components(), atom(), Declarations.t()) :: components()
  def attach(components, _name, %Declarations{attrs: [], slots: []}), do: components

  def attach(components, name, pending) do
    declarations = %{
      pending
      | attrs: Enum.reverse(pending.attrs),
        slots: Enum.reverse(pending.slots)
    }

    Map.put_new(components, name, declarations)
  end

  defp declaration(name, meta, rest),
    do: %Declaration{
      name: name,
      line: meta[:line],
      type: declaration_type(rest),
      opts: declaration_opts(rest)
    }

  # `attr :name, :type, opts` and `slot :name, opts`: the type is the first
  # argument after the name unless that argument is the options list.
  defp declaration_type([type | _rest]) when not is_list(type), do: type
  defp declaration_type(_rest), do: nil

  defp declaration_opts([opts]) when is_list(opts), do: opts
  defp declaration_opts([_type, opts]) when is_list(opts), do: opts
  defp declaration_opts([_type, opts, _block]) when is_list(opts), do: opts
  defp declaration_opts(_rest), do: []
end
