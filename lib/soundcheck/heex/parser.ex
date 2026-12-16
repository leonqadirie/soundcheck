defmodule Soundcheck.Heex.Parser do
  @moduledoc false
  # Recover at outer closing tags, EEx clause boundaries and end of input.
  # Mark unfinished elements and blocks `:missing` and discard stray closing
  # tags or EEx markers so checks can still use the tree.

  alias Soundcheck.Heex.Lexer
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.OffsetMap
  alias Soundcheck.Heex.Template
  alias Soundcheck.LineIndex
  alias Soundcheck.Span

  @void_elements ~w(area base br col embed hr img input keygen link meta param source track wbr)

  @doc """
  Parses `source` into a template.

  Options:

    * `:file` - the file that holds the template (default `"nofile"`)
    * `:origin` - `:file` (default) or `:sigil`
    * `:offset_map` - maps body positions to file positions (default identity)
    * `:owner` - the `{module, function}` that renders the template
  """
  @spec parse(String.t(), keyword()) :: Template.t()
  def parse(source, opts \\ []) when is_binary(source) do
    ctx = %{
      src: source,
      file: Keyword.get(opts, :file, "nofile"),
      map: Keyword.get(opts, :offset_map, OffsetMap.identity()),
      lines: LineIndex.new(source),
      # EEx turns `<%%` into `<%` outside its tags. Templates almost never
      # hold one, so decode only when this one does.
      escaped?: :binary.match(source, "<%%") != :nomatch
    }

    {root, errors} =
      source
      |> Lexer.tokenize()
      |> build(ctx)

    %Template{
      id: {ctx.file, file_position(ctx, 0)},
      file: ctx.file,
      origin: Keyword.get(opts, :origin, :file),
      owner: Keyword.get(opts, :owner),
      root: root,
      errors: errors
    }
  end

  # The innermost frame comes first. Collect children and clauses in reverse
  # until the frame closes.

  defp build(tokens, ctx) do
    {stack, errors} = Enum.reduce(tokens, {[{:root, nil, []}], []}, &step(&1, &2, ctx))

    {[{:root, nil, children}], errors} =
      unwind(stack, errors, byte_size(ctx.src), ctx, &match?([{:root, _, _}], &1))

    {Enum.reverse(children), Enum.reverse(errors)}
  end

  defp step({:text, meta}, state, ctx),
    do: append(state, %Node.Text{value: literal(ctx, meta), span: span(ctx, meta)})

  defp step({:comment, kind, meta}, state, ctx),
    do: append(state, %Node.Comment{value: slice(ctx, meta), kind: kind, span: span(ctx, meta)})

  defp step({:body_expr, meta}, state, ctx) do
    {ast, source} = decoded_expr(ctx, meta.code_start, meta.code_stop)
    append(state, %Node.BodyExpr{ast: ast, source: source, span: span(ctx, meta)})
  end

  defp step({:eex, :expr, marker, meta}, state, ctx) do
    {ast, source} = expr(ctx, slice(ctx, meta.code_start, meta.code_stop), meta.code_start)
    append(state, %Node.Eex{ast: ast, source: source, marker: marker, span: span(ctx, meta)})
  end

  defp step({:eex, :start, marker, %{start: start} = meta}, {stack, errors}, ctx) do
    source = slice(ctx, meta.code_start, meta.code_stop)

    block = %{
      head: %{source: source, code_start: meta.code_start, span: span(ctx, meta)},
      marker: marker,
      start: start,
      clauses: [],
      clause: %{source: source, start: start, code_start: nil}
    }

    {[{:block, block, []} | stack], errors}
  end

  defp step({:eex, kind, _marker, meta}, {stack, errors}, ctx) when kind in [:middle, :end] do
    %{start: start, stop: stop, code_start: code_start, code_stop: code_stop} = meta

    if Enum.any?(stack, &match?({:block, _, _}, &1)) do
      {[{:block, block, children} | rest], errors} =
        unwind(stack, errors, start, ctx, &match?([{:block, _, _} | _], &1))

      block = finish_clause(block, children, start, ctx)

      if kind == :middle do
        clause = %{
          source: slice(ctx, code_start, code_stop),
          start: start,
          code_start: code_start
        }

        {[{:block, %{block | clause: clause}, []} | rest], errors}
      else
        closer = slice(ctx, code_start, code_stop)
        append({rest, errors}, block_node(block, stop, :normal, closer, ctx))
      end
    else
      code = String.trim(slice(ctx, code_start, code_stop))
      add_error({stack, errors}, "unexpected `<% #{code} %>` outside a block", span(ctx, meta))
    end
  end

  defp step({:open, name, attrs, %{start: start, closing: closing} = meta}, state, ctx) do
    name = decode(ctx, name)
    kind = kind(name)

    element = %Node.Element{
      tag: name,
      kind: kind,
      attrs: Enum.map(attrs, &attribute(&1, ctx)),
      span: span(ctx, meta),
      open_span: span(ctx, meta)
    }

    cond do
      closing == :self ->
        append(state, %{element | close: :self})

      kind == :html and String.downcase(name) in @void_elements ->
        append(state, %{element | close: :void})

      true ->
        {stack, errors} = state
        {[{:element, {element, start}, []} | stack], errors}
    end
  end

  defp step({:close, name, %{start: start, stop: stop} = meta}, {stack, errors}, ctx) do
    name = decode(ctx, name)

    if open_element?(stack, name) do
      {[{:element, {element, _start}, children} | rest], errors} =
        unwind(stack, errors, start, ctx, &match?([{:element, {%{tag: ^name}, _}, _} | _], &1))

      append({rest, errors}, close_element(element, children, :normal, stop, ctx))
    else
      add_error({stack, errors}, "unmatched closing tag `</#{name}>`", span(ctx, meta))
    end
  end

  defp step({:error, message, meta}, state, ctx), do: add_error(state, message, span(ctx, meta))

  defp append({[{type, data, children} | rest], errors}, node),
    do: {[{type, data, [node | children]} | rest], errors}

  defp add_error({stack, errors}, message, span),
    do: {stack, [%Node.Error{message: message, span: span} | errors]}

  defp close_element(element, children, close, stop, ctx) do
    span = Span.new(ctx.file, element.span.start, file_position(ctx, stop))
    %{element | children: Enum.reverse(children), close: close, span: span}
  end

  # An element can close only within its EEx clause: the search stops at
  # the nearest block frame.
  defp open_element?([{:element, {%{tag: name}, _start}, _children} | _rest], name), do: true
  defp open_element?([{:element, _open, _children} | rest], name), do: open_element?(rest, name)
  defp open_element?(_stack, _name), do: false

  # Closes frames as `:missing` until `done?` accepts the stack.
  defp unwind([frame | rest] = stack, errors, at, ctx, done?) do
    if done?.(stack) do
      {stack, errors}
    else
      {stack, errors} = close_missing(frame, rest, errors, at, ctx)
      unwind(stack, errors, at, ctx, done?)
    end
  end

  defp close_missing({:element, {element, start}, children}, rest, errors, at, ctx) do
    {rest, errors}
    |> add_error("unclosed tag `<#{element.tag}>`", span(ctx, start, at))
    |> append(close_element(element, children, :missing, at, ctx))
  end

  defp close_missing({:block, block, children}, rest, errors, at, ctx) do
    block = finish_clause(block, children, at, ctx)

    {rest, errors}
    |> add_error("unclosed EEx block", span(ctx, block.start, at))
    |> append(block_node(block, at, :missing, "end", ctx))
  end

  defp finish_clause(block, children, stop, ctx) do
    clause = %Node.EexBlock.Clause{
      source: block.clause.source,
      ast: clause_head_ast(ctx, block.clause),
      span: span(ctx, block.clause.start, stop),
      children: Enum.reverse(children)
    }

    %{block | clauses: [clause | block.clauses]}
  end

  defp block_node(block, stop, close, closer, ctx) do
    %{source: source, code_start: code_start, span: head_span} = block.head

    %Node.EexBlock{
      head: %Node.EexBlock.Head{
        # Complete the opening expression with the original closing code.
        # `Enum.map(@xs, fn x ->` needs `end)`, while `for` needs only `end`.
        ast: parse_expr(ctx, source <> "\n" <> closer, code_start),
        source: source,
        span: head_span
      },
      clauses: Enum.reverse(block.clauses),
      marker: block.marker,
      span: span(ctx, block.start, stop),
      close: close
    }
  end

  defp attribute({name, value, meta}, ctx) do
    %Node.Attr{
      name: if(is_binary(name), do: decode(ctx, name), else: name),
      value: attr_value(value, ctx),
      span: span(ctx, meta),
      name_span: name_span(ctx, meta)
    }
  end

  # A `{@rest}` attribute has no name.
  defp name_span(ctx, %{name_start: start, name_stop: stop}), do: span(ctx, start, stop)
  defp name_span(_ctx, _meta), do: nil

  defp attr_value(nil, _ctx), do: nil

  defp attr_value({:string, delimiter, start, stop}, ctx),
    do: {:string, literal(ctx, start, stop), delimiter, span(ctx, start, stop)}

  defp attr_value({:expr, start, stop}, ctx) do
    {ast, source} = decoded_expr(ctx, start, stop)
    {:expr, ast, source, span(ctx, start, stop)}
  end

  # `source` starts at byte `start` of the template.
  defp expr(ctx, source, start), do: {parse_expr(ctx, source, start), source}

  # A curly expression between `start` and `stop`, with `<%%` decoded as
  # EEx does. Its AST keeps source positions.
  defp decoded_expr(%{escaped?: false} = ctx, start, stop),
    do: expr(ctx, slice(ctx, start, stop), start)

  defp decoded_expr(ctx, start, stop) do
    raw = slice(ctx, start, stop)
    source = decode(ctx, raw)
    {parse_expr(ctx, source, start, escape_columns(raw)), source}
  end

  # `code` starts at byte `start` of the template. `escapes` maps each line
  # of `code` to the columns after which decoding dropped a `%`.
  defp parse_expr(ctx, code, start, escapes \\ %{}) do
    opts = [columns: true, token_metadata: true, file: ctx.file, emit_warnings: false]

    case Code.string_to_quoted(code, opts) do
      {:ok, ast} ->
        ast
        |> Soundcheck.Columns.normalize_ast(code)
        |> restore_escapes(escapes)
        |> OffsetMap.remap_ast(ctx.map, body_position(ctx, start))

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Remove the arrow to parse a clause pattern on its own. Readers skip
  # heads such as `else` or multiple arguments that cannot stand alone.
  defp clause_head_ast(_ctx, %{code_start: nil}), do: nil

  defp clause_head_ast(ctx, %{source: source, code_start: code_start}) do
    code = String.replace(source, ~r/->\s*$/, "")
    parse_expr(ctx, code, code_start)
  end

  defp kind("." <> _), do: :local_component
  defp kind(":" <> _), do: :slot
  defp kind(<<c, _::binary>>) when c in ?A..?Z, do: :remote_component
  defp kind(_name), do: :html

  defp slice(ctx, %{start: start, stop: stop}), do: slice(ctx, start, stop)

  # EEx runs before HTML and turns `<%%` into `<%` everywhere outside its
  # tags, including names and curly expressions. Spans keep covering the
  # source.
  defp literal(ctx, %{start: start, stop: stop}), do: literal(ctx, start, stop)
  defp literal(ctx, start, stop), do: decode(ctx, slice(ctx, start, stop))

  defp decode(%{escaped?: false}, text), do: text
  defp decode(_ctx, text), do: String.replace(text, "<%%", "<%")

  # For each line of `raw`, the decoded column of the `%` each `<%%` keeps.
  # The dropped `%` followed it, so later columns move right by one.
  defp escape_columns(raw) do
    for {line, number} <- Enum.with_index(String.split(raw, "\n"), 1),
        escapes = :binary.matches(line, "<%%"),
        escapes != [],
        into: %{} do
      columns =
        escapes
        |> Enum.with_index()
        |> Enum.map(fn {{at, _length}, dropped} ->
          Soundcheck.Columns.count(binary_part(line, 0, at)) - dropped + 2
        end)

      {number, columns}
    end
  end

  defp restore_escapes(ast, escapes) when map_size(escapes) == 0, do: ast

  defp restore_escapes(ast, escapes),
    do: Macro.prewalk(ast, &Macro.update_meta(&1, fn meta -> restore_meta(meta, escapes) end))

  defp restore_meta(meta, escapes) do
    meta
    |> restore_position(escapes)
    |> Enum.map(fn
      {key, [_ | _] = nested} = pair ->
        if Keyword.keyword?(nested), do: {key, restore_position(nested, escapes)}, else: pair

      pair ->
        pair
    end)
  end

  defp restore_position(meta, escapes) do
    with column when is_integer(column) <- meta[:column],
         [_ | _] = columns <- Map.get(escapes, meta[:line], []) do
      Keyword.put(meta, :column, column + Enum.count(columns, &(&1 < column)))
    else
      _no_shift -> meta
    end
  end

  defp slice(ctx, start, stop), do: binary_part(ctx.src, start, stop - start)

  defp span(ctx, %{start: start, stop: stop}), do: span(ctx, start, stop)

  defp span(ctx, start, stop),
    do: Span.new(ctx.file, file_position(ctx, start), file_position(ctx, stop))

  defp file_position(ctx, offset), do: OffsetMap.to_file(ctx.map, body_position(ctx, offset))

  defp body_position(ctx, offset), do: LineIndex.position(ctx.lines, offset)
end
