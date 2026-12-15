defmodule Soundcheck.Rules.Meta.InvalidSuppressionTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Meta.InvalidSuppression

  @moduletag :tmp_dir

  # Write real files because suppression reads comments from disk.
  defp analyze_file(tmp_dir, comments, params \\ []) do
    file = Path.join(tmp_dir, "live.ex")

    source = """
    defmodule MyAppWeb.FeedLive do
      use MyAppWeb, :live_view
    #{comments}
      def mount(_params, _session, socket), do: {:ok, socket}
    end
    """

    File.write!(file, source)
    {source, analyze(InvalidSuppression, [{file, source}], params)}
  end

  test "fires on unknown ids and names, with a suggestion", %{tmp_dir: tmp_dir} do
    {source, diagnostics} =
      analyze_file(tmp_dir, "  # soundcheck:disable-next-line SC01O1, UnhandledEvnt -- legacy")

    assert [unknown_id, unknown_name] = diagnostics
    assert unknown_id.message =~ "`SC01O1` matches no soundcheck rule"
    assert unknown_id.message =~ "Did you mean `SC0101`?"
    assert unknown_name.message =~ "Did you mean `UnhandledEvent`?"
    assert text_at(source, unknown_id.primary) =~ ~r/^soundcheck:disable-next-line SC01O1/
  end

  test "files JavaScript findings under the JavaScript file, with no Elixir anchor", %{
    tmp_dir: tmp_dir
  } do
    js_dir = Path.join(tmp_dir, "js")
    File.mkdir_p!(js_dir)
    File.write!(Path.join(js_dir, "app.js"), "// soundcheck:disable-next-line SC1O02\n")

    assert [diagnostic] =
             analyze(InvalidSuppression, [{Path.join(tmp_dir, "live.ex"), ""}], [],
               js_paths: [js_dir]
             )

    assert diagnostic.primary.file == Path.join(js_dir, "app.js")
    assert diagnostic.anchor == nil
  end

  test "names the replacement of a former id instead of the closest current one", %{
    tmp_dir: tmp_dir
  } do
    {_source, diagnostics} =
      analyze_file(tmp_dir, "  # soundcheck:disable-next-line SC304, SC3xx -- legacy")

    assert [stream, family] = Enum.map(diagnostics, & &1.message)
    assert stream =~ "`SC304` is a former soundcheck id"
    assert stream =~ "Use `SC1101`."
    assert family =~ "Use `SC03xx`, `SC11xx`, `SC12xx`."
  end

  test "fires on a directive without selectors", %{tmp_dir: tmp_dir} do
    {_source, diagnostics} = analyze_file(tmp_dir, "  # soundcheck:disable-next-line -- why")
    assert [%{message: "This suppression names no rule" <> _}] = diagnostics
  end

  test "near miss: ids, family wildcards, and short names", %{tmp_dir: tmp_dir} do
    {_source, diagnostics} =
      analyze_file(
        tmp_dir,
        "  # soundcheck:disable-file SC0101, SC01xx, SC10xx, UndefinedHook -- generated"
      )

    assert diagnostics == []
  end

  test "fires on a wildcard whose width matches no rule id", %{tmp_dir: tmp_dir} do
    {_source, diagnostics} =
      analyze_file(tmp_dir, "  # soundcheck:disable-file SC2xxx -- generated")

    assert [%{message: "`SC2xxx` matches no soundcheck rule" <> _}] = diagnostics
  end

  test "strict reports suppressions without a reason", %{tmp_dir: tmp_dir} do
    comment = "  # soundcheck:disable-next-line SC0101"
    assert {_source, []} = analyze_file(tmp_dir, comment)

    assert {_source, [%{message: "This suppression gives no reason" <> _}]} =
             analyze_file(tmp_dir, comment, strict: true)
  end
end
