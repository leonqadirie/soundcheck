defmodule Soundcheck.Credo.Adapter do
  @moduledoc false
  # `use Soundcheck.Credo.Adapter, rule: rule` turns a module into the
  # Credo check for `rule`. Credo's id, category, priority, params and
  # explanations come from the rule, so `mix credo explain` and the
  # HexDocs page show what the rule declares. `Soundcheck.Credo.Checks`
  # generates one such module per rule in `Soundcheck.Rules`.
  #
  # Run the analysis in `run_on_all_source_files/3` so Credo checks the
  # project once rather than once per file. Filter by anchor only after
  # analysis: files outside the report can still affect the result.

  alias Credo.Execution.ExecutionIssues
  alias Credo.IssueMeta
  alias Credo.SourceFile
  alias Soundcheck.Baseline
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Once
  alias Soundcheck.Reporting
  alias Soundcheck.Rule
  alias Soundcheck.Suppression

  defmacro __using__(opts) do
    rule = opts |> Keyword.fetch!(:rule) |> Macro.expand(__CALLER__)

    check_opts =
      quote do
        [
          id: unquote(rule).id(),
          category: unquote(rule).category(),
          base_priority: unquote(rule).base_priority(),
          param_defaults: unquote(rule).param_defaults(),
          explanations: unquote(rule).explanations()
        ]
      end

    quote do
      use Credo.Check, unquote(check_opts)

      # Credo labels a check enabled by default only when its own
      # `.credo.exs` lists it, so rebuild the page from the rule's default.
      # This must follow `use Credo.Check`, which sets its own.
      Module.put_attribute(
        __MODULE__,
        :moduledoc,
        {__ENV__.line,
         Credo.Check.__build_moduledoc__(
           unquote(check_opts),
           unquote(rule.default?()),
           :soundcheck
         )}
      )

      @doc false
      def rule, do: unquote(rule)

      @impl Credo.Check
      def run(%SourceFile{} = source_file, params),
        do: unquote(__MODULE__).run_on_file(__MODULE__, source_file, params)

      @impl Credo.Check
      def run_on_all_source_files(exec, source_files, params),
        do: unquote(__MODULE__).run_on_all(__MODULE__, exec, source_files, params)
    end
  end

  @doc """
  The generated `run_on_all_source_files/3`: analyzes the project with
  `check`'s rule and appends the check's issues to the run. `Soundcheck.Reporting` decides
  which diagnostics get reported. A reported diagnostic becomes an issue
  when its anchor file is among `source_files`, which Credo has already
  narrowed to the files this check covers. Anchorless diagnostics are
  filed under their JavaScript file, and need at least one source file.
  """
  # Credo's generated per-file runner uses this private API to append
  # issues.
  @spec run_on_all(module(), Credo.Execution.t(), [SourceFile.t()], keyword()) :: :ok
  def run_on_all(_check, _exec, [], _params), do: :ok

  def run_on_all(check, exec, [first | _] = source_files, params) do
    {by_bucket, params} = analyze(check.rule(), params)
    anchored = Enum.flat_map(source_files, &file_issues(check, &1, by_bucket, params))

    # IssueMeta needs a parsed file even for JavaScript. Borrow one and
    # replace its filename on the issue.
    unanchored =
      for diagnostic <- Map.get(by_bucket, :unanchored, []),
          issue = to_issue(diagnostic, IssueMeta.for(first, params), check),
          do: %{issue | filename: Reporting.file(diagnostic)}

    ExecutionIssues.append(exec, anchored ++ unanchored)
  end

  @doc """
  The generated `run/2`: analyzes the project with `check`'s rule and
  returns the check's issues anchored in `source_file`. Credo itself calls
  `run_on_all_source_files/3`; `run/2` serves callers that hold one file.
  """
  @spec run_on_file(module(), SourceFile.t(), keyword()) :: [Credo.Issue.t()]
  def run_on_file(check, %SourceFile{} = source_file, params) do
    {by_bucket, params} = analyze(check.rule(), params)
    file_issues(check, source_file, by_bucket, params)
  end

  # Expand paths before matching: Credo uses relative filenames but the
  # graph can hold absolute ones.
  defp file_issues(check, %SourceFile{filename: filename} = source_file, by_bucket, params) do
    issue_meta = IssueMeta.for(source_file, params)
    by_bucket |> Map.get(Path.expand(filename), []) |> Enum.map(&to_issue(&1, issue_meta, check))
  end

  defp analyze(rule, params) do
    params = Rule.Config.resolve(rule, params)
    {graph, links} = Graph.Current.get(rule.needs())

    by_bucket =
      rule
      |> Rule.run(graph, links, params)
      |> Reporting.report(
        baseline: Once.run({__MODULE__, :baseline}, &Baseline.load/0),
        directives: &directives/1,
        excluded_paths: %{rule => Keyword.fetch!(params, :excluded_paths)}
      )
      |> Enum.group_by(&bucket/1)

    {by_bucket, params}
  end

  # Checks run concurrently and each reports on its own, so share parsed
  # directives across them.
  defp directives(file),
    do: Once.run({__MODULE__, :directives, file}, fn -> Suppression.file_directives(file) end)

  defp bucket(%Diagnostic{anchor: nil}), do: :unanchored
  defp bucket(%Diagnostic{anchor: anchor}), do: Path.expand(anchor.file)

  @doc """
  Projects a diagnostic onto a single-location Credo issue of `check` at
  its anchor. When the defect sits elsewhere (a
  `.heex` file), the message leads with that location. A diagnostic
  without an anchor becomes an issue without a line number, and its
  message leads with the primary location.
  """
  @spec to_issue(Diagnostic.t(), IssueMeta.t(), module()) :: Credo.Issue.t()
  def to_issue(%Diagnostic{anchor: anchor, primary: primary} = diagnostic, issue_meta, check) do
    {line, column} = if anchor, do: anchor.start, else: {nil, nil}
    {primary_line, primary_column} = primary.start

    location =
      if anchor && primary.file == anchor.file,
        do: "",
        else: "#{primary.file}:#{primary_line}:#{primary_column}: "

    suggestion = if diagnostic.suggestion, do: " #{diagnostic.suggestion}", else: ""

    issue_meta
    |> Credo.Check.format_issue(
      [
        message: "#{location}#{diagnostic.message}#{suggestion} (#{diagnostic.id})",
        line_no: line,
        column: column,
        trigger: Credo.Issue.no_trigger()
      ],
      check
    )
    # `no_trigger` stops Credo from deriving a column. Replace it with nil
    # before rendering: formatters call `to_string/1` on triggers for issues
    # with columns, and the sentinel tuple would raise.
    |> Map.merge(%{trigger: nil, meta: [soundcheck: diagnostic]})
  end
end
