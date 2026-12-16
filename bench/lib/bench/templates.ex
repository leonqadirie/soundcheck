defmodule Bench.Templates do
  @moduledoc """
  Template sets for the `templates` group, which times `Parser.parse/1`
  over whole sets so lexer and parser changes show up apart from the rest
  of the pipeline:

    * `real` - every `.heex` file and `~H` sigil under the directories in
      `BENCH_TEMPLATE_PATHS` (colon-separated), such as checkouts of real
      LiveView apps; skipped when the variable is unset
    * `corpus` - the medium corpus's templates
    * `large markup` - the corpus templates joined into one template of
      about 512 KB
    * `large eex` - one template of 1,000 EEx `if`/`else`/`end` and `for`
      blocks, the tag-heavy style of older `.html.heex` files
    * `large comments` - one template of 1,000 HTML comments, half with
      EEx tags inside

  Each set's size is printed before the run; divide a job's time by its
  template count for the time per template. Pass the same
  `BENCH_TEMPLATE_PATHS` to the save and the compare run.
  """

  alias Soundcheck.Elixir.Sigils
  alias Soundcheck.Graph.Input

  @large_bytes 512 * 1024

  @doc "The Benchee inputs: `{name, %{templates: [source]}}`."
  @spec inputs() :: [{String.t(), %{templates: [String.t()]}}]
  def inputs do
    corpus = templates_in([Bench.size_dir(:medium)])

    sets =
      real() ++
        [
          {"corpus", corpus},
          {"large markup", [large_markup(corpus)]},
          {"large eex", [repeat(eex_chunk(), 1_000)]},
          {"large comments", [repeat(comment_chunk(), 500)]}
        ]

    for {name, templates} <- sets do
      bytes = templates |> Enum.map(&byte_size/1) |> Enum.sum()
      Mix.shell().info("templates #{name}: #{length(templates)} templates, #{div(bytes, 1024)} KB")
      {name, %{templates: templates}}
    end
  end

  defp real do
    case System.get_env("BENCH_TEMPLATE_PATHS") do
      nil -> []
      paths -> [{"real", paths |> String.split(":", trim: true) |> templates_in()}]
    end
  end

  # Sorted so the same directories always give the same order.
  defp templates_in(dirs) do
    for dir <- dirs,
        file <- Enum.sort(Path.wildcard(Path.join(dir, "**/*.{ex,heex}"))),
        not String.contains?(file, ["/deps/", "/_build/", "/node_modules/"]),
        template <- file_templates(file),
        do: template
  end

  defp file_templates(file) do
    source = File.read!(file)

    cond do
      String.ends_with?(file, ".heex") ->
        [source]

      String.contains?(source, "~H") ->
        case Input.parse(file, source) do
          {:ok, input} -> for sigil <- Sigils.find(input.ast), do: sigil.body
          _error -> []
        end

      true ->
        []
    end
  end

  defp large_markup(corpus) do
    joined = Enum.join(corpus, "\n")
    copies = div(@large_bytes, max(byte_size(joined), 1)) + 1
    repeat(joined, copies)
  end

  defp eex_chunk do
    ~S"""
    <%= if @user do %>
      <p class="greeting">Hello, <%= @user.name %></p>
    <% else %>
      <a href="/login" phx-click="login">Log in</a>
    <% end %>
    <%= for item <- @items do %>
      <li id={"item-#{item.id}"}><%= item.title %></li>
    <% end %>
    """
  end

  defp comment_chunk do
    ~S"""
    <!-- section header, rendered for <%= @section %> -->
    <section class="card"><h2>{@title}</h2></section>
    <!-- TODO: move the {@footer} markup into a component -->
    <footer phx-click="close">Close</footer>
    """
  end

  defp repeat(chunk, n), do: chunk |> List.duplicate(n) |> IO.iodata_to_binary()
end
