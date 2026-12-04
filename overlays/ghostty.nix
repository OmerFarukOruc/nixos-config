# Ghostty 1.4.0 keeps a sentence-ending dot in a path match, so a click on
# "See /etc/hosts." opens "/etc/hosts.". The patch is upstream commit ff61ef60d:
# https://github.com/ghostty-org/ghostty/pull/15324
# Drop it once the packaged Ghostty source contains that commit.
_final: prev: {
  ghostty = prev.ghostty.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./ghostty-path-trailing-punctuation.patch ];
  });
}
