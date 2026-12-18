(lang dune 3.25)

(name EXPEM)

(generate_opam_files true)

(authors "Nate Kupec nate@kupec.us")

(maintainers "Nate Kupec nate@kupec.us")

(license MIT)

(package
 (name EXPEM)
 (synopsis "Protocol Emulator ASIC design written in Hardcaml")
 (description
  "EXtensible (serial) Protocol EMulator - programmable serial protocol emulator")
 (depends
  (ocaml (>= 5.1))
  (hardcaml (>= v0.17))
  (hardcaml_waveterm (>= v0.17))
  (ppx_hardcaml (>= v0.17))
  (core (>= v0.17))
  (ppx_jane (>= v0.17))))

; See the complete stanza docs at https://dune.readthedocs.io/en/stable/reference/dune-project/index.html
