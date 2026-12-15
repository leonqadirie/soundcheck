defmodule Soundcheck.OutputTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Diagnostic
  alias Soundcheck.Output.Encoder
  alias Soundcheck.Output.JSON, as: JSONOutput
  alias Soundcheck.Output.SARIF
  alias Soundcheck.Output.Text
  alias Soundcheck.Rules.Events.UnhandledEvent
  alias Soundcheck.Span

  @file_path "test/support/fixtures/events.ex"

  defp version, do: Mix.Project.config()[:version]

  defp diagnostic(overrides \\ []) do
    span = Span.new(@file_path, {34, 26}, {34, 30})

    struct!(
      %Diagnostic{
        rule: UnhandledEvent,
        id: "SC0101",
        message: "`phx-click=\"incr\"` has no matching `handle_event/3` clause.",
        suggestion: ~S|Did you mean "inc"?|,
        primary: span,
        anchor: span,
        related: [{Span.new(@file_path, {44, 3}, {44, 6}), "handlers are defined here"}]
      },
      overrides
    )
  end

  test "text shows the snippet with carets, the suggestion, related locations, and a summary" do
    text = Text.render([diagnostic(), diagnostic(resolution: {:unverifiable, :css_selector})])

    assert text =~ "SC0101 warning: `phx-click=\"incr\"`"
    assert text =~ " --> #{@file_path}:34:26"
    assert text =~ ~s(34 |       <button phx-click="incr">typo</button>)
    assert text =~ "   |                          ^^^^\n"
    assert text =~ ~s(= help: Did you mean "inc"?)
    assert text =~ "= note: handlers are defined here"
    assert text =~ "(unverifiable: css_selector)"
    assert String.ends_with?(text, "\nsoundcheck: 1 finding, 1 unverifiable\n")
  end

  test "text without findings prints only the summary" do
    assert Text.render([]) == "soundcheck: 0 findings\n"
  end

  @tag :tmp_dir
  test "text locates codepoints but underlines whole graphemes", %{tmp_dir: dir} do
    file = Path.join(dir, "text.heex")
    File.write!(file, "e\u0301 e\u0301!")
    text = Text.render([diagnostic(primary: Span.new(file, {1, 4}, {1, 6}), related: [])])
    assert text =~ "#{file}:1:4"
    assert text =~ "  |   ^\n"
  end

  test "text with colour styles the plain text and links the id to the check's docs" do
    diagnostics = [diagnostic(), diagnostic(resolution: {:unverifiable, :css_selector})]
    colored = Text.render(diagnostics, color: true)

    assert colored =~
             "\e]8;;https://hexdocs.pm/soundcheck/#{version()}/Soundcheck.Check.Warning.UnhandledEvent.html\e\\"

    assert colored =~ "\e[1;31mwarning:\e[0m"
    assert colored =~ "\e[1;31m^^^^\e[0m"
    assert colored =~ "\e[1;36m^^^\e[0m"

    stripped = String.replace(colored, ~r/\e\[[0-9;]*m|\e\]8;;[^\e]*\e\\/, "")
    assert stripped == Text.render(diagnostics)
  end

  test "json carries every location" do
    [entry] = [diagnostic()] |> JSONOutput.render() |> JSON.decode!()

    assert %{
             "id" => "SC0101",
             "resolution" => "resolved",
             "location" => %{
               "file" => @file_path,
               "line" => 34,
               "column" => 26,
               "end_column" => 30
             },
             "related" => [%{"line" => 44, "label" => "handlers are defined here"}]
           } = entry
  end

  test "sarif 2.1.0 carries rules, related locations, and levels" do
    sarif =
      [diagnostic(), diagnostic(resolution: {:unverifiable, :css_selector})]
      |> SARIF.render([UnhandledEvent])
      |> JSON.decode!()

    assert %{"version" => "2.1.0", "runs" => [run]} = sarif
    assert run["columnKind"] == "unicodeCodePoints"

    assert [%{"id" => "SC0101", "name" => "UnhandledEvent", "helpUri" => help_uri}] =
             run["tool"]["driver"]["rules"]

    assert help_uri ==
             "https://hexdocs.pm/soundcheck/#{version()}/Soundcheck.Check.Warning.UnhandledEvent.html"

    assert run["tool"]["driver"]["version"] == version()

    assert [resolved, unverifiable] = run["results"]
    assert resolved["level"] == "warning"
    assert unverifiable["level"] == "note"
    assert resolved["message"]["text"] =~ ~s(Did you mean "inc"?)

    assert [%{"id" => 1, "message" => %{"text" => "handlers are defined here"}}] =
             resolved["relatedLocations"]

    assert %{"startLine" => 34, "startColumn" => 26, "endColumn" => 30} =
             hd(resolved["locations"])["physicalLocation"]["region"]
  end

  # Each map holds one key: entries follow map order, which is unspecified.
  test "the encoder indents by two spaces, one entry or element per line" do
    assert Encoder.encode([1, %{"a\"" => [nil, "q\n"]}, [], %{}, %{b: %{c: :d}}]) == """
           [
             1,
             {
               "a\\"": [
                 null,
                 "q\\n"
               ]
             },
             [],
             {},
             {
               "b": {
                 "c": "d"
               }
             }
           ]\
           """
  end
end
