defmodule Soundcheck.Output.Text do
  @moduledoc false
  # Renders findings for the terminal, with every location they involve:
  #
  #     SC101 warning: `phx-click="sav"` has no matching `handle_event/3` clause in `MyAppWeb.PostLive`.
  #       --> lib/my_app_web/live/post_live.ex:14:23
  #        |
  #     14 |     <button phx-click="sav">Save</button>
  #        |                       ^^^
  #        = help: Did you mean "save"?
  #
  # `color: true` adds ANSI styles and makes the check id an OSC 8 hyperlink
  # to the check's page on hexdocs. The text between the escape sequences is
  # the same in both modes.

  alias Soundcheck.Diagnostic
  alias Soundcheck.Output.Docs
  alias Soundcheck.Span

  # SGR parameters. The renderer writes the escape sequences itself, so it
  # stays free of `IO` calls; the caller decides whether a terminal reads
  # the output.
  @bold "1"
  @faint "2"
  @green "32"
  @cyan "36"

  @category_colors %{
    consistency: "36",
    design: "35",
    readability: "34",
    refactor: "33",
    warning: "31"
  }

  @spec render([Diagnostic.t()], color: boolean()) :: String.t()
  def render(diagnostics, opts \\ []) do
    color? = Keyword.get(opts, :color, false)
    sources = diagnostics |> Enum.flat_map(&files/1) |> Enum.uniq() |> Map.new(&{&1, lines(&1)})

    body = Enum.map_join(diagnostics, "\n", &diagnostic(&1, sources, color?))
    body <> summary(diagnostics)
  end

  defp diagnostic(%Diagnostic{} = d, sources, color?) do
    accent = [@bold | List.wrap(@category_colors[category(d)])]

    header =
      "#{d.id |> paint([@bold], color?) |> link(d.rule, color?)} " <>
        "#{paint("#{category(d)}:", accent, color?)} " <>
        "#{paint(d.message, [@bold], color?)}#{paint(resolution(d), [@faint], color?)}\n"

    related =
      Enum.map_join(d.related, fn {span, label} ->
        "   #{paint("= note:", [@cyan], color?)} #{label}\n" <>
          location(span, sources, [@bold, @cyan], color?)
      end)

    help =
      if d.suggestion,
        do: "   #{paint("= help:", [@green], color?)} #{d.suggestion}\n",
        else: ""

    header <> location(d.primary, sources, accent, color?) <> help <> related
  end

  defp location(%Span{file: file, start: {line, column}} = span, sources, accent, color?) do
    gutter = String.duplicate(" ", String.length(Integer.to_string(line)))
    bar = paint("|", [@faint], color?)

    snippet =
      sources
      |> Map.get(file, %{})
      |> Map.get(line)
      |> case do
        nil ->
          ""

        text ->
          {prefix, rest} = Soundcheck.Columns.split(text, column - 1)

          "#{gutter} #{bar}\n" <>
            "#{paint(line, [@faint], color?)} #{bar} #{text}\n" <>
            "#{gutter} #{bar} #{String.duplicate(" ", String.length(prefix))}" <>
            "#{paint(carets(span, rest), accent, color?)}\n"
      end

    "#{gutter}#{paint("-->", [@faint], color?)} #{file}:#{line}:#{column}\n" <> snippet
  end

  defp paint(text, _sgr, false), do: to_string(text)
  defp paint("", _sgr, true), do: ""
  defp paint(text, sgr, true), do: "\e[#{Enum.join(sgr, ";")}m#{text}\e[0m"

  # OSC 8: terminals without hyperlink support print `text` alone.
  defp link(text, _rule, false), do: text
  defp link(text, rule, true), do: "\e]8;;#{Docs.url(rule)}\e\\#{text}\e]8;;\e\\"

  defp carets(%Span{start: {line, column}, stop: {stop_line, stop_column}}, text) do
    marked =
      if stop_line == line,
        do: elem(Soundcheck.Columns.split(text, max(stop_column - column, 0)), 0),
        else: text

    String.duplicate("^", max(String.length(marked), 1))
  end

  defp resolution(%Diagnostic{resolution: {:unverifiable, reason}}),
    do: " (unverifiable: #{reason})"

  defp resolution(_diagnostic), do: ""

  defp category(%Diagnostic{rule: rule}), do: rule.category()

  defp files(%Diagnostic{primary: primary, related: related}),
    do: [primary.file | Enum.map(related, fn {span, _label} -> span.file end)]

  defp lines(file) do
    case File.read(file) do
      {:ok, source} ->
        source
        |> String.split("\n")
        |> Enum.with_index(1)
        |> Map.new(fn {text, n} -> {n, text} end)

      {:error, _reason} ->
        %{}
    end
  end

  defp summary(diagnostics) do
    unverifiable = Enum.count(diagnostics, &Diagnostic.unverifiable?/1)
    findings = length(diagnostics) - unverifiable

    "\n#{findings} #{plural(findings, "finding")}" <>
      if(unverifiable > 0, do: ", #{unverifiable} unverifiable", else: "") <> "\n"
  end

  defp plural(1, word), do: word
  defp plural(_count, word), do: word <> "s"
end
