defmodule Soundcheck.Graph.JSTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Graph.JS

  @tag :tmp_dir
  test "reports unreadable JavaScript files alongside the extracted facts", %{tmp_dir: tmp_dir} do
    File.write!(Path.join(tmp_dir, "app.js"), "export const Hooks = {}\n")
    File.ln_s!(Path.join(tmp_dir, "missing.js"), Path.join(tmp_dir, "broken.js"))

    assert {[%{file: file}], [broken]} = JS.load([tmp_dir])
    assert broken == Path.join(tmp_dir, "broken.js")
    assert Path.basename(file) == "app.js"
  end

  @tag :tmp_dir
  test "extracts a JavaScript file once when js_paths overlap", %{tmp_dir: tmp_dir} do
    hooks = Path.join(tmp_dir, "hooks")
    File.mkdir_p!(hooks)
    File.write!(Path.join(tmp_dir, "app.js"), "export const Hooks = {}\n")
    File.write!(Path.join(hooks, "chart.js"), "export default {}\n")

    assert {facts, []} = JS.load([tmp_dir, hooks, Path.join(tmp_dir, "./hooks")])

    assert facts |> Enum.map(&Path.basename(&1.file)) |> Enum.sort() == ["app.js", "chart.js"]
  end

  @tag :tmp_dir
  test "scans a js_path under vendor but skips vendor dirs inside a js_path", %{tmp_dir: tmp_dir} do
    files = %{
      "assets/js/app.js" => "export const Hooks = {}\n",
      "assets/js/vendor/topbar.js" => "export default {}\n",
      "assets/js/node_modules/lib/index.js" => "export default {}\n",
      "assets/vendor/hooks/chart.js" => "export default {}\n",
      "assets/vendor/hooks/vendor/dep.js" => "export default {}\n",
      "assets/vendor/hooks/charts/vendor/dep.js" => "export default {}\n",
      "assets/vendor/other.js" => "export default {}\n"
    }

    for {relative, source} <- files do
      path = Path.join(tmp_dir, relative)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, source)
    end

    js_paths = Enum.map(["assets/js", "assets/vendor/hooks"], &Path.join(tmp_dir, &1))
    assert {facts, []} = JS.load(js_paths)

    assert facts |> Enum.map(&Path.relative_to(&1.file, tmp_dir)) |> Enum.sort() ==
             ["assets/js/app.js", "assets/vendor/hooks/chart.js"]
  end
end
