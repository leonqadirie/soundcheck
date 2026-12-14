# Run this with `elixir`: Mix would compile the old corpus first, so a
# broken corpus could block its own regeneration.
Code.require_file("lib/bench.ex", __DIR__)
Code.require_file("lib/bench/corpus.ex", __DIR__)

fingerprint = Bench.Corpus.generate()
IO.puts("corpus written to #{Bench.corpus_dir()} (fingerprint #{fingerprint})")
