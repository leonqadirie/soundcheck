# Credo resolves filenames and JS roots from the working directory. This
# fixture lives under `test/`, so the default exclusions hide every module.
# The `plugin_defaults` case deliberately keeps the graph exclusion.
js_paths = ["test/integration/fixtures/plugin_smoke/assets/js"]

%{
  configs: [
    %{
      name: "default",
      files: %{included: ["lib/"]},
      plugins: [{Soundcheck, [js_paths: js_paths, graph_excluded_paths: []]}],
      checks: %{
        extra: [
          {Soundcheck.Check.Warning.UndeclaredComponentAttr,
           [excluded_paths: [], priority: :higher]},
          # Credo hides low-priority issues without --strict.
          {Soundcheck.Check.Design.UnusedHook, [excluded_paths: [], priority: :high]},
          {Soundcheck.Check.Readability.InvalidSuppression, [excluded_paths: [], priority: :high]}
        ]
      }
    },
    %{
      name: "plugin_defaults",
      files: %{included: ["lib/"]},
      plugins: [{Soundcheck, [js_paths: js_paths]}]
    }
  ]
}
