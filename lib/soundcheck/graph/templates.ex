defmodule Soundcheck.Graph.Templates do
  @moduledoc false
  # Phoenix resolves `embed_templates` roots relative to the caller. A
  # LiveView or LiveComponent without `render/1` can instead use a colocated
  # template named after the last segment of its module.

  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Elixir.Phoenix.EmbedTemplates
  alias Soundcheck.Graph.Load
  alias Soundcheck.Heex.Parser
  alias Soundcheck.Heex.Template

  @doc """
  Loads embedded and colocated HEEx templates and reports unreadable files.
  Parses each file once and keeps one template per distinct owner, in the
  order the modules list the file.
  """
  @spec load([ModuleIndex.Entry.t()]) :: {[Template.t()], [Path.t()]}
  def load(modules) do
    listings = modules |> Enum.flat_map(&heex_files/1) |> Enum.uniq()

    owners =
      Enum.group_by(listings, fn {file, _owner} -> file end, fn {_file, owner} -> owner end)

    listings
    |> Enum.map(fn {file, _owner} -> file end)
    |> Enum.uniq()
    |> Load.files(fn file, source ->
      template = Parser.parse(source, file: file)
      Enum.map(owners[file], &%{template | owner: &1})
    end)
  end

  defp heex_files(%ModuleIndex.Entry{name: nil}), do: []

  defp heex_files(%ModuleIndex.Entry{} = module) do
    dir = Path.dirname(module.file)

    embedded =
      for %EmbedTemplates{pattern: pattern, root: root, suffix: suffix} <-
            module.embed_templates,
          file <- Path.wildcard(Path.join(embed_root(dir, root), pattern <> ".heex")),
          do: {file, {module.name, function_name(file, suffix)}}

    embedded ++ colocated(module, dir)
  end

  # Keep template paths relative when the owning module's path is relative.
  defp embed_root(dir, nil), do: dir

  defp embed_root(dir, root) do
    expanded = Path.expand(root, dir)
    if Path.type(dir) == :absolute, do: expanded, else: Path.relative_to_cwd(expanded)
  end

  defp colocated(%ModuleIndex.Entry{kind: kind} = module, dir)
       when kind in [:live_view, :live_component] do
    name = colocated_filename(module.name)

    # Listing the directory keeps a broken symlink, which `File.regular?/1`
    # would drop, so the build reports it as unreadable.
    with false <- Map.has_key?(module.functions, {:render, 1}),
         {:ok, names} <- File.ls(dir),
         true <- name in names do
      [{Path.join(dir, name), {module.name, :render}}]
    else
      _absent -> []
    end
  end

  defp colocated(_module, _dir), do: []

  defp colocated_filename(module_name) do
    [last | _] = module_name |> Module.split() |> Enum.reverse()
    Macro.underscore(last) <> ".html.heex"
  end

  # Match the function name `embed_templates/2` creates at compile time.
  # Each file and suffix pair contributes at most one atom.
  defp function_name(file, suffix) do
    name = file |> Path.basename() |> Path.rootname() |> Path.rootname()
    # reach:disable-next-line unsafe_atom_creation
    String.to_atom(name <> suffix)
  end
end
