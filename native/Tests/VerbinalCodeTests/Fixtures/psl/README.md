# PSL reference, pinned

The keyword inventory and the grammar summary of [szautkin/psl](https://github.com/szautkin/psl), copied at commit
`2f4c5e81088ad6e8ff53c19abe0cc9c7c4bfff64` (`reference/keyword-inventory.md`, `reference/grammar-summary.md`).

PSL has no formal grammar yet ("not a formal EBNF — that's on the roadmap"), so `PSLCompilerTests` checks every
block opener, closer and clause the Blueprint compiler writes against the keywords these two files name. Bumping the
copy is a reviewed change: refresh both files, update the commit above, and re-check the golden files.
