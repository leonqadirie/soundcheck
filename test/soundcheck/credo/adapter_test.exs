defmodule Soundcheck.Credo.AdapterTest do
  use Soundcheck.CheckCase, async: false

  alias Soundcheck.Graph

  # Notify the test process on each analysis. On OTP 28+, repeated calls can
  # return unequal regex defaults even when they match the same text.
  defmodule CountingRule do
    use Soundcheck.Rule,
      id: "SC9999",
      name: "Counting",
      base_priority: :normal,
      category: :warning,
      confidence: :high,
      tier: :syntactic,
      default: false,
      summary: "Counts its analyses",
      param_defaults: [patterns: [~r/Repo$/]],
      explanations: [check: "Counts its analyses."]

    @impl Soundcheck.Rule
    def analyze(_graph, _links, params) do
      send(params[:notify], :analyzed)
      []
    end
  end

  defmodule CountingCheck do
    use Soundcheck.Credo.Adapter, rule: CountingRule
  end

  test "run_on_all_source_files/3 analyzes the project once, however many files Credo hands it" do
    sources = [
      {"lib/a.ex", "defmodule A do\nend\n"},
      {"lib/b.ex", "defmodule B do\nend\n"}
    ]

    Graph.Current.prepare(inputs(sources), js_paths: [])
    source_files = for {file, source} <- sources, do: Credo.SourceFile.parse(source, file)

    assert :ok =
             CountingCheck.run_on_all_source_files(Credo.Execution.build(), source_files,
               notify: self()
             )

    assert_received :analyzed
    refute_received :analyzed
  end

  test "the Credo check takes its metadata, params and explanation from the rule" do
    assert CountingCheck.rule() == CountingRule
    assert CountingCheck.id() == "SC9999"
    assert CountingCheck.category() == :warning
    assert CountingCheck.base_priority() == :normal
    assert CountingCheck.explanations() == CountingRule.explanations()
    assert Keyword.keys(CountingCheck.param_defaults()) == [:excluded_paths, :strict, :patterns]
  end

  defmodule DefaultRule do
    use Soundcheck.Rule,
      id: "SC9998",
      name: "Default",
      base_priority: :normal,
      category: :warning,
      confidence: :high,
      tier: :syntactic,
      default: true,
      summary: "Runs by default",
      explanations: [check: "Runs by default."]

    @impl Soundcheck.Rule
    def analyze(_graph, _links, _params), do: []
  end

  # Credo decides "enabled by default" from its own config, which never
  # lists this module.
  test "the check's docs say whether the plugin enables its rule by default" do
    docs? = Code.get_compiler_option(:docs)
    Code.put_compiler_option(:docs, true)
    on_exit(fn -> Code.put_compiler_option(:docs, docs?) end)

    for {rule, expected} <- [{DefaultRule, "enabled"}, {CountingRule, "disabled"}] do
      check = Module.concat(__MODULE__, "#{rule.name()}Docs")

      [{^check, binary}] =
        Code.compile_quoted(
          quote do
            defmodule unquote(check), do: use(Soundcheck.Credo.Adapter, rule: unquote(rule))
          end
        )

      {:ok, {^check, [{~c"Docs", chunk}]}} = :beam_lib.chunks(binary, [~c"Docs"])
      {:docs_v1, _, _, _, %{"en" => doc}, _, _} = :erlang.binary_to_term(chunk)

      assert doc =~ "This check is #{expected} by default."
    end
  end
end
