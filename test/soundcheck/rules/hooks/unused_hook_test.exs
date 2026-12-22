defmodule Soundcheck.Rules.Hooks.UnusedHookTest do
  use Soundcheck.CheckCase

  alias Soundcheck.Rules.Hooks.UnusedHook

  @moduletag :tmp_dir

  defp located(tmp_dir, files) do
    for {name, source} <- files, do: File.write!(Path.join(tmp_dir, name), source)

    for diagnostic <- analyze(UnusedHook, "", [], js_paths: [tmp_dir]) do
      %{file: file, start: {line, _column}} = diagnostic.primary
      [_, hook] = Regex.run(~r/^Hook `(\w+)`/, diagnostic.message)
      {hook, Path.basename(file), line}
    end
    |> Enum.sort()
  end

  test "locates hooks an index file re-exports by name", %{tmp_dir: tmp_dir} do
    assert located(tmp_dir, [
             {"app.js",
              """
              import * as Hooks from "./index"

              new LiveSocket("/live", Socket, {hooks: Hooks})
              """},
             {"index.js",
              """
              import Chart from "./chart"
              export {Chart}
              export {Copy} from "./copy"
              export class Classy {}
              """},
             {"chart.js", "\n\nexport default {mounted() {}}"}
           ]) == [{"Chart", "chart.js", 3}, {"Classy", "index.js", 4}, {"Copy", "index.js", 3}]
  end

  test "locates hooks a default-exported object collects", %{tmp_dir: tmp_dir} do
    assert located(tmp_dir, [
             {"app.js",
              """
              import Hooks from "./index"

              new LiveSocket("/live", Socket, {hooks: Hooks})
              """},
             {"index.js",
              """
              import Chart from "./chart"
              export default {Chart, Made: make(), Inline: {}}
              """},
             {"chart.js", "\nexport default {mounted() {}}"}
           ]) == [{"Chart", "chart.js", 2}, {"Inline", "index.js", 2}, {"Made", "app.js", 3}]
  end
end
