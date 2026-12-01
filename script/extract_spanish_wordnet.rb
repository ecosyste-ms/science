# frozen_string_literal: true

lemmas = Hash.new { |words, sense| words[sense] = [] }
definitions = {}
File.foreach(ARGV.fetch(0), encoding: "UTF-8", chomp: true) do |line|
  sense, field, value, definition = line.split("\t", 4)
  case field
  when "spa:lemma"
    word = value.unicode_normalize(:nfc)
    lemmas[sense] << word if word == word.downcase && word.match?(/\A\p{L}+\z/)
  when "spa:def"
    definitions[sense] = definition
  end
end

lemmas.sort.each do |sense, words|
  puts [sense, definitions[sense], *words.uniq.sort].join("\t")
end
