defmodule Soundcheck.Analysis.Connected do
  @moduledoc false
  # Only `connected?(socket)` and boolean literals have a known value. For
  # example, `connected?(socket) and flag?` is false during HTTP mount but
  # unknown once connected.

  @typedoc "The value of a condition in one run; `:either` when the run does not fix it."
  @type outcome :: boolean() | :either

  # A value is `:exact` when it is the boolean itself, and `:truthy` or
  # `:falsy` when only a condition can use it: `flag && connected?(socket)`
  # may be `nil`, which a `false` pattern does not match.
  #
  # `vars` holds the values of the variables in scope.

  @negations [:not, :!]
  @conjunctions [:and, :&&]
  @disjunctions [:or, :||]
  @blocks [:do, :else, :rescue, :catch, :after]

  @doc "The value `condition` takes in the run that `connected?` selects."
  @spec outcome(Macro.t(), boolean()) :: outcome()
  def outcome(condition, connected?) when is_boolean(connected?),
    do: truth(condition, run(connected?))

  defp run(connected?), do: %{connected?: connected?, vars: %{}}

  defp truth(condition, run) do
    case value(condition, run) do
      {:exact, value} -> value
      :truthy -> true
      :falsy -> false
      :either -> :either
    end
  end

  defp value(literal, _run) when is_boolean(literal), do: {:exact, literal}
  defp value({:connected?, _, [_socket]}, run), do: {:exact, run.connected?}
  defp value({{:., _, [_module, :connected?]}, _, [_socket]}, run), do: {:exact, run.connected?}

  defp value({name, _, context}, run) when is_atom(name) and is_atom(context),
    do: Map.get(run.vars, name, :either)

  defp value({:=, _, [_pattern, value]}, run), do: value(value, run)

  defp value({negation, _, [condition]}, run) when negation in @negations do
    case truth(condition, run) do
      :either -> :either
      value -> {:exact, not value}
    end
  end

  defp value({op, _, [left, right]}, run) when op in @conjunctions,
    do: connective(left, right, run, false)

  defp value({op, _, [left, right]}, run) when op in @disjunctions,
    do: connective(left, right, run, true)

  defp value(_expression, _run), do: :either

  # `decisive` is the operand value that fixes the connective's result:
  # `false` for a conjunction, `true` for a disjunction. A left operand
  # with that value is the result.
  defp connective(left, right, run, decisive) do
    case {truth(left, run), truth(right, run)} do
      {^decisive, _right} -> value(left, run)
      {:either, ^decisive} -> if decisive, do: :truthy, else: :falsy
      {:either, _right} -> :either
      {_left, _right} -> value(right, run)
    end
  end

  @doc "The `{taken, other}` bodies of an `if` or `unless` when its condition holds."
  @spec branches(:if | :unless, keyword()) :: {Macro.t(), Macro.t()}
  def branches(:if, branches), do: {branches[:do], branches[:else]}
  def branches(:unless, branches), do: {branches[:else], branches[:do]}

  @doc """
  The operands of `condition` that the selected run can evaluate, in source
  order. A connective skips its right operand when the left one decides it:
  the disconnected run never evaluates `flag?()` in
  `connected?(socket) and flag?()`.
  """
  @spec reachable(Macro.t(), boolean()) :: [Macro.t()]
  def reachable({negation, _, [condition]}, connected?) when negation in @negations,
    do: reachable(condition, connected?)

  def reachable({op, _, [left, right]}, connected?) when op in @conjunctions,
    do: reachable(left, right, connected?, false)

  def reachable({op, _, [left, right]}, connected?) when op in @disjunctions,
    do: reachable(left, right, connected?, true)

  def reachable(operand, _connected?), do: [operand]

  defp reachable(left, right, connected?, decisive) do
    if outcome(left, connected?) == decisive,
      do: reachable(left, connected?),
      else: reachable(left, connected?) ++ reachable(right, connected?)
  end

  @doc """
  Replaces the code in `ast` that the selected run cannot reach with `nil`.
  Follows `if`, `unless`, `case`, `cond`, `with`, comprehension filters, and
  short-circuit operators, and variables that hold a `connected?/1` result
  until something rebinds them.
  """
  @spec prune(Macro.t(), boolean()) :: Macro.t()
  def prune(ast, connected?), do: scoped(ast, run(connected?))

  # Bindings inside a branch or clause end with it.
  defp scoped(ast, run) do
    {ast, _run} = walk(ast, run)
    ast
  end

  # Returns the pruned node and the bindings the next expression sees.
  defp walk({kind, meta, [condition, branches]}, run)
       when kind in [:if, :unless] and is_list(branches) do
    {walked, inner} = walk(condition, run)

    dead =
      case {kind, truth(condition, run)} do
        {_kind, :either} -> nil
        {:if, holds?} -> if holds?, do: :else, else: :do
        {:unless, holds?} -> if holds?, do: :do, else: :else
      end

    branches = for {key, body} <- branches, do: {key, if(key != dead, do: scoped(body, inner))}
    {{kind, meta, [walked, branches]}, inner}
  end

  defp walk({op, meta, [left, right]}, run) when op in @conjunctions or op in @disjunctions do
    {walked, inner} = walk(left, run)
    skips_right? = truth(left, run) == op in @disjunctions
    {{op, meta, [walked, if(not skips_right?, do: scoped(right, inner))]}, inner}
  end

  defp walk({:=, meta, [pattern, value]}, run) do
    {walked, inner} = walk(value, run)
    {{:=, meta, [pattern, walked]}, bind(inner, pattern, value(value, run))}
  end

  defp walk({:|>, _, [subject, {:case, meta, [blocks]}]}, run),
    do: walk({:case, meta, [subject, blocks]}, run)

  defp walk({:case, meta, [subject, [do: clauses]]}, run) do
    {walked, inner} = walk(subject, run)
    {{:case, meta, [walked, [do: clauses(clauses, {subject, run}, inner)]]}, inner}
  end

  defp walk({:cond, meta, [[do: clauses]]}, run) when is_list(clauses) do
    {clauses, _decided?} =
      Enum.map_reduce(clauses, false, fn
        {:->, meta, _clause}, true ->
          {{:->, meta, [[nil], nil]}, true}

        {:->, meta, [[condition], body]}, false ->
          {walked, inner} = walk(condition, run)
          holds? = truth(condition, run)
          body = if holds? != false, do: scoped(body, inner)
          {{:->, meta, [[walked], body]}, holds? == true}

        malformed, false ->
          {malformed, false}
      end)

    {{:cond, meta, [[do: clauses]]}, run}
  end

  defp walk({:with, meta, [_ | _] = args}, run) do
    {blocks, clauses} = Enum.split_with(args, &is_list/1)

    # `failed` collects the clauses that may not match, each with the
    # bindings it saw.
    {clauses, {inner, failed, matched?}} =
      Enum.map_reduce(clauses, {run, [], true}, fn
        _clause, {_run, _failed, false} = ended ->
          {nil, ended}

        {:<-, meta, [pattern, value]}, {run, failed, true} ->
          {walked, inner} = walk(value, run)
          match = match(pattern, value, run)
          failed = if match == true, do: failed, else: [{value, run} | failed]
          inner = bind(inner, pattern, value(value, run))
          {{:<-, meta, [pattern, walked]}, {inner, failed, match != false}}

        expression, {run, failed, true} ->
          {walked, inner} = walk(expression, run)
          {walked, {inner, failed, true}}
      end)

    blocks =
      Enum.map(Enum.concat(blocks), fn
        {:do, body} -> {:do, if(matched?, do: scoped(body, inner))}
        {:else, _clauses} when failed == [] -> {:else, nil}
        {:else, else_clauses} -> {:else, clauses(else_clauses, only(failed, run), run)}
        malformed -> malformed
      end)

    {{:with, meta, clauses ++ [blocks]}, run}
  end

  defp walk({:for, meta, [_ | _] = args}, run) do
    {args, _ended} =
      Enum.map_reduce(args, {run, true}, fn
        {:<-, meta, [pattern, value]}, {run, runs?} ->
          {walked, inner} = walk(value, run)
          {{:<-, meta, [pattern, walked]}, {bind(inner, pattern, :either), runs?}}

        options, {run, runs?} when is_list(options) ->
          options =
            for {key, value} <- options,
                do: {key, if(runs? or key != :do, do: scoped(value, run))}

          {options, {run, runs?}}

        filter, {run, runs?} ->
          {walked, inner} = walk(filter, run)
          {walked, {inner, runs? and truth(filter, run) != false}}
      end)

    {{:for, meta, args}, run}
  end

  # The clauses of `fn`, `receive`, `try` and `reduce:` bodies.
  defp walk({:->, meta, [patterns, body]}, run),
    do: {{:->, meta, [patterns, scoped(body, bind(run, patterns, :either))]}, run}

  defp walk({form, meta, args}, run) when is_list(args) do
    {form, run} = walk(form, run)
    {args, run} = walk(args, run)
    {{form, meta, args}, run}
  end

  defp walk({block, body}, run) when block in @blocks, do: {{block, scoped(body, run)}, run}

  defp walk({left, right}, run) do
    {left, run} = walk(left, run)
    {right, run} = walk(right, run)
    {{left, right}, run}
  end

  defp walk(list, run) when is_list(list), do: Enum.map_reduce(list, run, &walk/2)
  defp walk(leaf, run), do: {leaf, run}

  # Clauses are tried in order, so none after a certain match runs.
  # `subject` comes with the bindings it was evaluated under.
  defp clauses(clauses, {subject, subject_run}, run) when is_list(clauses) do
    {clauses, _decided?} =
      Enum.map_reduce(clauses, false, fn
        {:->, meta, [[pattern], body]}, decided? ->
          match = if decided?, do: false, else: match(pattern, subject, subject_run)
          inner = bind(run, pattern, value(subject, subject_run))
          body = if match != false, do: scoped(body, inner)
          {{:->, meta, [[pattern], body]}, decided? or match == true}

        malformed, decided? ->
          {malformed, decided?}
      end)

    clauses
  end

  defp clauses(malformed, _subject, _run), do: malformed

  # The value an `else` receives is known only when one clause can fail.
  defp only([failed], _run), do: failed
  defp only(_several, run), do: {:unknown, run}

  # Whether `pattern` matches the value of `subject`.
  defp match({:when, _, [pattern, _guard]}, subject, run),
    do: if(match(pattern, subject, run) == false, do: false, else: :either)

  defp match({name, _, context}, _subject, _run) when is_atom(name) and is_atom(context), do: true

  defp match({left, right}, {left_subject, right_subject}, run),
    do: match_all([left, right], [left_subject, right_subject], run)

  defp match({:{}, _, patterns}, {:{}, _, subjects}, run), do: match_all(patterns, subjects, run)

  defp match(literal, subject, run) when is_boolean(literal) or is_nil(literal),
    do: match_literal(literal, value(subject, run))

  defp match(_pattern, _subject, _run), do: :either

  defp match_literal(literal, {:exact, value}), do: literal == value
  defp match_literal(true, :falsy), do: false
  defp match_literal(false, :truthy), do: false
  defp match_literal(nil, :truthy), do: false
  defp match_literal(_literal, _uncertain), do: :either

  defp match_all(patterns, subjects, run) do
    matches = Enum.zip_with(patterns, subjects, &match(&1, &2, run))

    cond do
      length(patterns) != length(subjects) or false in matches -> false
      :either in matches or repeated_variable?(patterns) -> :either
      true -> true
    end
  end

  # `{x, x}` matches only when both elements are equal.
  defp repeated_variable?(patterns) do
    names = Enum.reject(variables(patterns), &(&1 == :_))
    names != Enum.uniq(names)
  end

  # Every other variable in a pattern gets a value the run does not fix.
  defp bind(run, {:when, _, [pattern, _guard]}, value), do: bind(run, pattern, value)

  defp bind(run, {name, _, context}, value)
       when is_atom(name) and is_atom(context) and value != :either,
       do: put_in(run.vars[name], value)

  defp bind(run, pattern, _value) do
    %{run | vars: Map.drop(run.vars, variables(pattern))}
  end

  defp variables(pattern) do
    for {name, _, context} when is_atom(name) and is_atom(context) <- Macro.prewalker(pattern),
        do: name
  end
end
