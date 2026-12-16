# The journal is append-only. Walk backwards so a successful restore closes
# only the rows before it, and an older group can resurface after another
# group is undone. Callers must check the exit code before using any output.
BEGIN { FS = "\t" }
NR == 1 { if ($0 != "time\tgroup\top\ttarget\told\tnew") exit 1; next }
NF != 6 || $1 == "" || $2 == "" || $4 == "" { exit 1 }
$3 == "restored" { if ($4 != "restore.sh" || $5 != "" || $6 != "") exit 1; done[NR] = $2; next }
$3 !~ /^(disable|setting|install|revoke|role|ime|appop|doze|start|wallpaper|netblock|netallow|netchain)$/ { exit 1 }
$2 == "ALL" || $5 == "" || $6 == "" { exit 1 }
$3 == "netchain" && ($4 != "chain3" || ($5 != "true" && $5 != "false")) { exit 1 }
$3 == "netblock" || $3 == "netallow" {
  if ($5 != ($4 ":allow") && $5 != ($4 ":deny")) exit 1
}
{ row[NR] = $0; group[NR] = $2; op[NR] = $3; target[NR] = $4 }
END {
  if (!NR) exit 1
  for (i = NR; i > 1; --i) {
    if (i in done) {
      if (done[i] == "ALL") break
      closed[done[i]] = 1
      continue
    }
    if (group[i] in closed) continue
    net = op[i] == "netblock" || op[i] == "netallow"
    key = (net ? "network" : op[i]) SUBSEP target[i]
    if (blocked) {
      if (net && !(key in seen) && op[i] == "netblock") print target[i]
      seen[key] = 1
    } else if (want != "" && group[i] != want) {
      newer[key] = 1
      if (net && !(key in seen) && op[i] == "netblock") other_block = 1
      seen[key] = 1
    } else {
      # Refuse to overwrite another group's later change to the same target
      # or switch off the shared firewall chain under a newer block.
      if ((key in newer) || (op[i] == "netchain" && other_block)) {
        print "restore the newer group first (conflict with " target[i] ")" > "/dev/stderr"
        exit 1
      }
      print row[i]
    }
  }
}
