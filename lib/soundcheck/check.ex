defmodule Soundcheck.Check do
  @moduledoc false
  # Each check supplies `analyze/3`. The macro derives rule metadata, Credo
  # callbacks and explanation text from the same options. Use `:needs` for
  # graph links and `:tier_note` when only part of a check needs compiled
  # code.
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
  alias Soundcheck.PathFilter
  alias Soundcheck.Rule
  alias Soundcheck.Suppression

  @required_rule_options [:confidence, :tier, :default, :summary]
  @rule_options @required_rule_options ++ [:tier_note, :needs]

  @param_docs [
    excluded_paths:
      "Paths the check does not report in (binaries as path segments, or regexes). " <>
        "The files still feed the analysis; the plugin's `graph_excluded_paths` leaves files out of it.",
    strict: "Unused."
  ]

  @tier_notes [
    syntactic: "syntactic (works without compiling)",
    semantic: "semantic (run `mix compile` before `mix credo`)"
  ]

  defmacro __using__(opts) do
    {rule_opts, credo_opts} = Keyword.split(opts, @rule_options)
    rule_opts = validate_rule_options!(rule_opts)

    # Both sides are keyword-list ASTs; the check's own defaults win.
    defaults =
      quote do: [excluded_paths: Soundcheck.PathFilter.default_excluded_paths(), strict: false]

    credo_opts =
      credo_opts
      |> Keyword.update(:param_defaults, defaults, &Keyword.merge(defaults, &1))
      |> Keyword.update!(:explanations, &explanations(&1, rule_opts))

    quote do
      @behaviour Soundcheck.Rule

      use Credo.Check, unquote(credo_opts)

      @impl Soundcheck.Rule
      def confidence, do: unquote(rule_opts[:confidence])

      @impl Soundcheck.Rule
      def tier, do: unquote(rule_opts[:tier])

      @impl Soundcheck.Rule
      def default?, do: unquote(rule_opts[:default])

      @impl Soundcheck.Rule
      def summary, do: unquote(rule_opts[:summary])

      @impl Soundcheck.Rule
      def needs, do: unquote(rule_opts[:needs])

      @impl Credo.Check
      def run(%SourceFile{} = source_file, params),
        do: Soundcheck.Check.run_on_file(__MODULE__, source_file, params)

      @impl Credo.Check
      def run_on_all_source_files(exec, source_files, params),
        do: Soundcheck.Check.run_on_all(__MODULE__, exec, source_files, params)
    end
  end

  # Validate at the `use` site so errors name the check and its bad options
  # rather than pointing into generated code.
  defp validate_rule_options!(rule_opts) do
    case @required_rule_options -- Keyword.keys(rule_opts) do
      [] ->
        rule_opts
        |> Keyword.validate!([tier_note: nil, needs: []] ++ @required_rule_options)
        |> tap(&validate_needs!(&1[:needs]))

      missing ->
        raise ArgumentError,
              "use Soundcheck.Check is missing required options: #{inspect(missing)}"
    end
  end

  defp validate_needs!(needs) do
    case needs -- Graph.Links.all() do
      [] ->
        :ok

      unknown ->
        raise ArgumentError, "use Soundcheck.Check got unknown needs: #{inspect(unknown)}"
    end
  end

  # `explanations` is the keyword list AST from the check's `use` call; the
  # `:check` text may be a sigil, so the footer joins it at runtime.
  defp explanations(explanations, rule_opts) do
    tier = rule_opts[:tier_note] || @tier_notes[rule_opts[:tier]]
    footer = "\nConfidence: #{rule_opts[:confidence]}. Tier: #{tier}.\n"

    explanations
    |> Keyword.update!(:check, &quote(do: unquote(&1) <> unquote(footer)))
    |> Keyword.update(:params, @param_docs, &Keyword.merge(@param_docs, &1))
  end

  @doc """
  The generated `run_on_all_source_files/3`: analyzes the project and
  appends the check's issues to the run. A diagnostic becomes an issue
  when its anchor file is among `source_files`, which Credo has already
  narrowed to the files this check covers. Anchorless diagnostics are
  filed under their JavaScript file, and need at least one source file.
  """
  # Credo's generated per-file runner uses this private API to append
  # issues.
  @spec run_on_all(module(), Credo.Execution.t(), [SourceFile.t()], keyword()) :: :ok
  def run_on_all(_check, _exec, [], _params), do: :ok

  def run_on_all(check, exec, [first | _] = source_files, params) do
    resolved = resolve_params(check, params)
    by_bucket = Enum.group_by(diagnostics(check, resolved), &bucket/1)

    anchored =
      for source_file <- source_files,
          issue <- file_issues(check, source_file, by_bucket, resolved),
          do: issue

    ExecutionIssues.append(exec, anchored ++ unanchored_issues(check, first, by_bucket, resolved))
  end

  @doc """
  The generated `run/2`: analyzes the project and returns the check's
  issues anchored in `source_file`. Credo itself calls
  `run_on_all_source_files/3`; `run/2` serves callers that hold one file.
  """
  @spec run_on_file(module(), SourceFile.t(), keyword()) :: [Credo.Issue.t()]
  def run_on_file(check, %SourceFile{} = source_file, params) do
    resolved = resolve_params(check, params)
    by_bucket = Enum.group_by(diagnostics(check, resolved), &bucket/1)
    file_issues(check, source_file, by_bucket, resolved)
  end

  # Expand paths before matching: Credo uses relative filenames but the
  # graph can hold absolute ones.
  defp file_issues(check, %SourceFile{filename: filename} = source_file, by_bucket, params) do
    if PathFilter.excluded?(filename, Keyword.fetch!(params, :excluded_paths)) do
      []
    else
      issue_meta = IssueMeta.for(source_file, params)

      by_bucket
      |> Map.get(Path.expand(filename), [])
      |> Enum.map(&to_issue(&1, issue_meta, check))
    end
  end

  # IssueMeta needs a parsed file even for JavaScript. Borrow one and
  # replace its filename on the issue.
  defp unanchored_issues(check, source_file, by_bucket, params) do
    issue_meta = IssueMeta.for(source_file, params)

    for diagnostic <- Map.get(by_bucket, :unanchored, []),
        file = Path.relative_to_cwd(diagnostic.primary.file),
        not PathFilter.excluded?(file, Keyword.fetch!(params, :excluded_paths)),
        do: %{to_issue(diagnostic, issue_meta, check) | filename: file}
  end

  defp diagnostics(check, params) do
    {graph, links} = Graph.Current.get(check.needs())

    check
    |> Rule.run(graph, links, params)
    |> Rule.drop_silenced(baseline(), &directives/1)
  end

  defp directives(file),
    do: Once.run({__MODULE__, :directives, file}, fn -> Suppression.file_directives(file) end)

  defp bucket(%Diagnostic{anchor: nil}), do: :unanchored
  defp bucket(%Diagnostic{anchor: anchor}), do: Path.expand(anchor.file)

  defp baseline, do: Once.run({__MODULE__, :baseline}, &Baseline.load/0)

  # Preserve Credo's `priority` and `exit_status` overrides for
  # `format_issue/3`.
  defp resolve_params(check, params), do: Keyword.merge(check.param_defaults(), params)

  @doc """
  Projects a diagnostic onto a single-location Credo issue at its anchor.
  When the defect sits elsewhere (a `.heex` file), the message leads with
  that location. A diagnostic without an anchor becomes an issue without a
  line number, and its message leads with the primary location.
  """
  @spec to_issue(Diagnostic.t(), IssueMeta.t(), module()) :: Credo.Issue.t()
  def to_issue(%Diagnostic{} = diagnostic, issue_meta, check) do
    {line, column} = if diagnostic.anchor, do: diagnostic.anchor.start, else: {nil, nil}

    location =
      if diagnostic.anchor && diagnostic.primary.file == diagnostic.anchor.file,
        do: "",
        else: "#{format_position(diagnostic.primary)}: "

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

  defp format_position(%{file: file, start: {line, column}}), do: "#{file}:#{line}:#{column}"
end
