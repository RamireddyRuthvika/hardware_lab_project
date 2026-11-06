# vivado_build.tcl : build one bitstream per program (and program the board) from the Vivado Tcl console.
# Every folder is given as a PATH: you do NOT have to cd anywhere and nothing has to be copied into the repository.
#
# In the Vivado Tcl console (bottom of the window; Window > Tcl Console). Use forward slashes, or put the path in {braces}:
#     set REPO     {C:/Users/ruthv/Documents/hardware_lab_project}   ;# the folder that contains rtl/ and fpga/
#     set DEMO_KIT {C:/Users/ruthv/Downloads/demo_kit/demo_kit}      ;# the folder that contains benchmarks/
#     source {C:/Users/ruthv/Downloads/demo_kit/demo_kit/vivado_build.tcl}
#     check_paths                                                    ;# every line must say ok
#     build_benchmark vecadd                                         ;# 15-25 min. Any of the 18 names in $DEMO_KIT/benchmarks/rv32im/
#     program_bit vecadd                                             ;# board connected, power switch ON
#
# USE YOUR EXISTING VIVADO PROJECT instead (no repo folder needed): File > Open Project > pick the .xpr, then in the Tcl console:
#     set DEMO_KIT {C:/Users/ruthv/Downloads/demo_kit/demo_kit}
#     source {C:/Users/ruthv/Downloads/demo_kit/demo_kit/vivado_build.tcl}
#     check_project                       ;# lists the project's sources, part, top, and the OPT / PRED_MODE it will build
#     build_in_project vecadd             ;# sets the two hex file names as generics of the project, runs it, saves <home>/tomasulo_build/vivado_bits/vecadd.bit
#     program_bit vecadd
#
# Optional variables (set them before the build if your folders are laid out differently):
#     set RTL_DIR  {...}   ;# default $REPO/rtl         set FPGA_DIR {...}   ;# default $REPO/fpga
#     set OUT_DIR  {...}   ;# default $REPO, or ~/tomasulo_build if REPO has a space  (the build goes to $OUT_DIR/vivado_build/<name>, the bitstream to $OUT_DIR/vivado_bits/<name>.bit)
# If REPO is not set, the current folder (pwd) is used as the repository. Spaces in REPO / DEMO_KIT are fine; OUT_DIR must have none.
# FEATURES OFF build (for the on-board before/after demo), under a different name so vecadd.bit is not overwritten:
#     set EXTRA_GENERICS {OPT=0 PRED_MODE=1}
#     build_prog $DEMO_KIT/benchmarks/rv32im/vecadd vecadd_opt0
#     set EXTRA_GENERICS {}                  ;# back to the normal build
# FEATURES-OFF bitstream for the on-board before/after demo, with the same few commands as the normal build (project open):
#     set DEMO_KIT {C:/Users/ruthv/Downloads/demo_kit/demo_kit}
#     source {C:/Users/ruthv/Downloads/demo_kit/demo_kit/vivado_build.tcl}
#     check_project
#     build_opt0 vecadd                   ;# OPT=0, PRED_MODE=1 (every speed option off, always-taken) -> <home>/tomasulo_build/vivado_bits/vecadd_opt0.bit
#     program_bit vecadd_opt0             ;# the normal one stays:  program_bit vecadd
# SEVERAL OPTIMISATION LEVELS of the same program, one bitstream each (project open, same 3 first commands as above):
#     build_level vecadd 0 1              ;# all speed options off      -> program_bit vecadd_o0p1
#     build_level vecadd 31 3             ;# the board design           -> program_bit vecadd_o31p3
#     build_levels vecadd {{0 1} {15 1} {31 3}}     ;# all three, one after the other (about 25 min each)
# Other commands:   build_prog <folder-with-imem.hex-and-dmem.hex> <name> [core_div]     (e.g. a folder written by demo.py --fpga)
# The 3rd argument is the clock divider: 16 = 50 MHz (default). If the printed WNS is negative use 20 (40 MHz), 24 (33.3 MHz) or 32 (25 MHz).
# Part: xc7a100tcsg324-1 (Nexys A7-100T). For the Nexys A7-50T change it in build_prog to xc7a50ticsg324-1L.
# Not tested on a real Vivado by the author of this file: if a command is rejected, the message names it.

proc _need {path} {
    if {![file exists $path]} { error "missing: $path" }
}

# value of ::NAME (or the default), backslashes turned into forward slashes, normalised
proc _var {name default} {
    set v ""
    if {[info exists ::$name]} { set v [set ::$name] }
    if {$v eq ""} { set v $default }
    return [file normalize [string map {\\ /} $v]]
}

proc _home {} {
    if {[info exists ::env(USERPROFILE)]} { return [file normalize [string map {\\ /} $::env(USERPROFILE)]] }
    return [file normalize ~]
}

# optional extra generics for the build, e.g.   set EXTRA_GENERICS {OPT=0 PRED_MODE=1}   (all speed options off, always-taken predictor)
# leave it unset (or set it to {}) for the normal build: OPT = 31, PRED_MODE = 3
proc _extra {} {
    if {[info exists ::EXTRA_GENERICS] && $::EXTRA_GENERICS ne ""} { return " $::EXTRA_GENERICS" }
    return ""
}

proc _dirs {} {
    set repo [_var REPO [pwd]]
    set out0 [_home]/tomasulo_build                          ;# default output folder ...
    if {[info exists ::REPO] && $::REPO ne "" && [string first " " $repo] < 0} { set out0 $repo }   ;# ... or the repository, if REPO is set and has no space
    return [dict create repo $repo rtl [_var RTL_DIR $repo/rtl] fpga [_var FPGA_DIR $repo/fpga] \
                        kit [_var DEMO_KIT $repo/demo_kit] out [_var OUT_DIR $out0]]
}

proc check_paths {} {
    set d [_dirs]
    set bad 0
    puts "--- folders"
    foreach k {repo rtl fpga kit out} {
        set v [dict get $d $k]
        set ok [file isdirectory $v]
        if {$k eq "out"} { puts [format "  %-5s %-80s %s" $k $v [expr {$ok ? "ok" : "(will be created)"}]]; continue }
        if {!$ok} { set bad 1 }
        puts [format "  %-5s %-80s %s" $k $v [expr {$ok ? "ok" : "MISSING"}]]
    }
    puts "--- files"
    set kit [dict get $d kit]
    foreach {what p} [list \
            fpga/top_fpga.v    [dict get $d fpga]/top_fpga.v \
            fpga/nexys_a7.xdc  [dict get $d fpga]/nexys_a7.xdc \
            rtl/core.v         [dict get $d rtl]/core.v \
            vecadd/imem.hex    $kit/benchmarks/rv32im/vecadd/imem.hex \
            vecadd/dmem.hex    $kit/benchmarks/rv32im/vecadd/dmem.hex] {
        set ok [file exists $p]
        if {!$ok} { set bad 1 }
        puts [format "  %-18s %s" $what [expr {$ok ? "ok" : "MISSING: $p"}]]
    }
    if {$bad} { puts "== something is MISSING: fix REPO / DEMO_KIT (forward slashes, or {braces}) and run check_paths again" } else { puts "== all paths ok: run  build_benchmark vecadd" }
}

proc build_prog {hexdir tag {core_div 16}} {
    set d [dict create {*}[_dirs]]
    set rtlDir [dict get $d rtl]; set fpgaDir [dict get $d fpga]; set out [dict get $d out]
    set imem [file normalize [string map {\\ /} $hexdir]/imem.hex]
    set dmem [file normalize [string map {\\ /} $hexdir]/dmem.hex]
    foreach f [list $imem $dmem] { _need $f }
    foreach f {top_fpga.v uart_tx.v clk_gen.v seven_seg.v nexys_a7.xdc} { _need $fpgaDir/$f }
    set rtl [glob -nocomplain $rtlDir/*.v]
    if {[llength $rtl] == 0} { error "no .v files in $rtlDir  (set REPO or RTL_DIR, then run check_paths)" }
    # the hex file names go into a Verilog string parameter, which cannot hold a space: build from a copy under OUT_DIR
    if {[string first " " $out] >= 0} { error "OUT_DIR has a space: $out . Run  set OUT_DIR {C:/tomasulo_build}  and try again." }
    set hexcopy $out/hex/$tag
    file mkdir $hexcopy
    file copy -force $imem $hexcopy/imem.hex
    file copy -force $dmem $hexcopy/dmem.hex
    set imem $hexcopy/imem.hex
    set dmem $hexcopy/dmem.hex

    set clk_hz [expr {800000000 / $core_div}]          ;# 100 MHz * CORE_MULT(8) / CORE_DIV
    set proj   $out/vivado_build/$tag
    file delete -force $proj
    create_project -force $tag $proj -part xc7a100tcsg324-1
    add_files -norecurse $rtl
    add_files -norecurse [list $fpgaDir/top_fpga.v $fpgaDir/uart_tx.v $fpgaDir/clk_gen.v $fpgaDir/seven_seg.v]
    add_files -fileset constrs_1 -norecurse $fpgaDir/nexys_a7.xdc
    set_property include_dirs [list $rtlDir] [current_fileset]
    set_property top top_fpga [current_fileset]
    set_property generic "IMEM_FILE=\"$imem\" DMEM_FILE=\"$dmem\" CORE_DIV=$core_div CLK_HZ=$clk_hz[_extra]" [current_fileset]
    puts "== $tag: IMEM_FILE=$imem  DMEM_FILE=$dmem  core clock [expr {$clk_hz / 1000000.0}] MHz"

    launch_runs impl_1 -to_step write_bitstream -jobs 4   ;# runs synthesis first by itself
    wait_on_run impl_1
    foreach r {synth_1 impl_1} {
        if {[get_property PROGRESS [get_runs $r]] ne "100%"} {
            error "$r did not finish: read $proj/$tag.runs/$r/runme.log (or the Messages tab)"
        }
    }
    set bit $proj/$tag.runs/impl_1/top_fpga.bit
    _need $bit
    file mkdir $out/vivado_bits
    file copy -force $bit $out/vivado_bits/$tag.bit

    set wns "n/a"
    catch { set wns [get_property STATS.WNS [get_runs impl_1]] }
    puts "== done: $out/vivado_bits/$tag.bit   WNS = $wns ns at [expr {$clk_hz / 1000000.0}] MHz"
    if {[string is double -strict $wns] && $wns < 0} {
        puts "== WARNING: negative slack. Do not use this bitstream at this clock: rebuild with a larger core_div (see the top of this file)."
    }
    return $out/vivado_bits/$tag.bit
}

proc build_benchmark {name {core_div 16}} {
    set kit [dict get [_dirs] kit]
    return [build_prog $kit/benchmarks/rv32im/$name $name $core_div]
}

proc _grep {file pattern} {
    set r {}
    set f [open $file r]
    foreach l [split [read $f] "\n"] { if {[regexp $pattern $l]} { lappend r [string trim $l] } }
    close $f
    return $r
}

proc check_project {} {
    if {[catch {current_project} pr]} { error "no project is open: File > Open Project, pick the .xpr, then run check_project again" }
    puts "project : [get_property NAME $pr]   ([get_property DIRECTORY $pr])"
    puts "part    : [get_property PART $pr]   (Nexys A7-100T = xc7a100tcsg324-1, A7-50T = xc7a50ticsg324-1L)"
    puts "top     : [get_property top [current_fileset]]   (must be top_fpga)"
    puts "generics: [get_property generic [current_fileset]]"
    puts "--- design sources"
    foreach f [get_files -of_objects [get_filesets sources_1]] { puts "  $f" }
    puts "--- constraints"
    foreach f [get_files -of_objects [get_filesets constrs_1]] { puts "  $f" }
    puts "--- what this project will build (must say OPT = 31 and PRED_MODE = 3)"
    foreach {nm pat} {core.v {parameter +(OPT|PRED_MODE) } top_fpga.v {parameter +(OPT|PRED_MODE|CORE_DIV|CLK_HZ|IMEM_FILE|DMEM_FILE) }} {
        set fl [get_files -quiet -filter "NAME =~ */$nm" -of_objects [get_filesets sources_1]]
        if {[llength $fl] == 0} { puts "  $nm: NOT IN THE PROJECT"; continue }
        foreach f $fl {
            puts "  $f"; foreach l [_grep $f $pat] { puts "      $l" }
            if {$nm eq "top_fpga.v"} {
                if {[llength [_grep $f {module div42}]]} { set u {A0 CYC INS BR FLU CPI IPC  (newest: with CPI and IPC)} } elseif {[llength [_grep $f {msg_byte\(idx, a0_f, cyc_f, ins_f, br_f, fl_f\)}]]} { set u {A0 CYC INS BR FLU  (older: no CPI/IPC yet - replace top_fpga.v)} } else { set u {A0 CYC INS only  (old top_fpga.v - replace it)} }
                puts "      UART line: $u"
            }
        }
    }
}

# build_in_project <name | folder> [core_div] [tag] : run the OPEN project with another program (the project's own sources are not edited)
#   name   = a benchmark in $DEMO_KIT/benchmarks/rv32im/ (vecadd, bubble, ...)
#   folder = any folder that holds imem.hex and dmem.hex, e.g. one written by  python3 demo_kit/demo.py sort --fpga
#   tag    = the name of the result  <OUT_DIR>/vivado_bits/<tag>.bit   (default: the name, or the folder's last name)
proc build_in_project {name {core_div 16} {tag ""}} {
    if {[catch {current_project} pr]} { error "no project is open: File > Open Project, pick the .xpr" }
    set d [_dirs]; set kit [dict get $d kit]; set out [dict get $d out]
    set arg [string map {\\ /} $name]
    if {[file isdirectory $arg]} { set src [file normalize $arg]; set name [file tail $src] } else { set src $kit/benchmarks/rv32im/$name }
    if {$tag ne ""} { set name $tag }
    foreach f {imem.hex dmem.hex} { _need $src/$f }
    if {[string first " " $out] >= 0} { error "OUT_DIR has a space: $out . Run  set OUT_DIR {C:/tomasulo_build}  and try again." }
    set hexcopy $out/hex/$name
    file mkdir $hexcopy
    file copy -force $src/imem.hex $hexcopy/imem.hex
    file copy -force $src/dmem.hex $hexcopy/dmem.hex
    set top [get_property top [current_fileset]]
    if {$top ne "top_fpga"} { error "the project's top module is '$top', not top_fpga (check_project)" }
    set clk_hz [expr {800000000 / $core_div}]
    set_property generic "IMEM_FILE=\"$hexcopy/imem.hex\" DMEM_FILE=\"$hexcopy/dmem.hex\" CORE_DIV=$core_div CLK_HZ=$clk_hz[_extra]" [current_fileset]
    puts "== $name: IMEM_FILE=$hexcopy/imem.hex  core clock [expr {$clk_hz / 1000000.0}] MHz   (generics set on the open project)"
    reset_run synth_1
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    foreach r {synth_1 impl_1} {
        if {[get_property PROGRESS [get_runs $r]] ne "100%"} { error "$r did not finish: open the Messages / Log tab of the project" }
    }
    set bit [get_property DIRECTORY [get_runs impl_1]]/$top.bit
    _need $bit
    file mkdir $out/vivado_bits
    file copy -force $bit $out/vivado_bits/$name.bit
    set wns "n/a"
    catch { set wns [get_property STATS.WNS [get_runs impl_1]] }
    puts "== done: $out/vivado_bits/$name.bit   WNS = $wns ns at [expr {$clk_hz / 1000000.0}] MHz"
    if {[string is double -strict $wns] && $wns < 0} { puts "== WARNING: negative slack. Rebuild with a larger core_div: build_in_project $name 20" }
    return $out/vivado_bits/$name.bit
}

# build_opt0 <name | folder> [core_div] : same as build_in_project, but with every speed option OFF (OPT=0, PRED_MODE=1: always taken).
#   Result: <OUT_DIR>/vivado_bits/<name>_opt0.bit  (the normal <name>.bit is not touched).  The project's generics are put back afterwards.
proc build_opt0 {name {core_div 16}} {
    if {[catch {current_project} pr]} { error "no project is open: File > Open Project, pick the .xpr" }
    set g0 [get_property generic [current_fileset]]
    set had [info exists ::EXTRA_GENERICS]
    if {$had} { set old $::EXTRA_GENERICS }
    set ::EXTRA_GENERICS {OPT=0 PRED_MODE=1}
    set tag "[file tail [string map {\\ /} $name]]_opt0"
    set rc [catch {build_in_project $name $core_div $tag} res]
    if {$had} { set ::EXTRA_GENERICS $old } else { unset ::EXTRA_GENERICS }
    catch { set_property generic $g0 [current_fileset] }
    if {$rc} { error $res }
    puts "== features-off bitstream ready: program_bit $tag    (the project's generics are back to what they were before)"
    return $res
}

# build_level <name | folder> <OPT> <PRED_MODE> [core_div] : like build_in_project, with these speed options -> <OUT_DIR>/vivado_bits/<name>_o<OPT>p<PRED_MODE>.bit
#   build_level vecadd 0 1     every speed option off, always-taken       -> vecadd_o0p1.bit
#   build_level vecadd 15 1    + back-to-back ALU, fused address, early load wake-up, FAST FETCH -> vecadd_o15p1.bit
#   build_level vecadd 31 3    the board design (same as build_in_project vecadd, other file name) -> vecadd_o31p3.bit
#   The project's generics are put back afterwards.
proc build_level {name opt pm {core_div 16}} {
    if {[catch {current_project} pr]} { error "no project is open: File > Open Project, pick the .xpr" }
    set g0 [get_property generic [current_fileset]]
    set had [info exists ::EXTRA_GENERICS]
    if {$had} { set old $::EXTRA_GENERICS }
    set ::EXTRA_GENERICS "OPT=$opt PRED_MODE=$pm"
    set tag "[file tail [string map {\\ /} $name]]_o${opt}p${pm}"
    set rc [catch {build_in_project $name $core_div $tag} res]
    if {$had} { set ::EXTRA_GENERICS $old } else { unset ::EXTRA_GENERICS }
    catch { set_property generic $g0 [current_fileset] }
    if {$rc} { error $res }
    puts "== ready: program_bit $tag"
    return $res
}

# build_levels <name> {{OPT PRED_MODE} ...} [core_div] : several levels one after the other (about 25 min each; a failed one is reported at the end)
#   build_levels vecadd {{0 1} {31 3}}
proc build_levels {name levels {core_div 16}} {
    set done {}; set failed {}
    foreach lv $levels {
        lassign $lv o p
        puts "======== level OPT=$o PRED_MODE=$p ([llength $done] done, [llength $failed] failed) ========"
        if {[catch {build_level $name $o $p $core_div} res]} { lappend failed "OPT=$o PM=$p: $res"; puts "== FAILED: $res" } else { lappend done $res }
    }
    puts "======== levels finished ========"
    foreach b $done { puts "  ok     $b" }
    foreach f $failed { puts "  FAILED $f" }
}

# build_queue {vecadd bubble {C:/x/fpga_files/sort}} [core_div] : build several programs one after the other (about 20 min each),
# a failed one is reported at the end and the rest continue. Every item is a benchmark name or a folder with imem.hex / dmem.hex.
proc build_queue {items {core_div 16}} {
    set done {}; set failed {}
    foreach it $items {
        puts "======== queue: building $it ([llength $done] done, [llength $failed] failed) ========"
        if {[catch {build_in_project $it $core_div} res]} { lappend failed "$it: $res"; puts "== FAILED: $it : $res" } else { lappend done $res }
    }
    puts "======== queue finished ========"
    foreach b $done { puts "  ok     $b" }
    foreach f $failed { puts "  FAILED $f" }
}

# program_bit vecadd   (looks for $OUT_DIR/vivado_bits/vecadd.bit)   or   program_bit C:/anywhere/some.bit
proc program_bit {bit} {
    set bit [string map {\\ /} $bit]
    if {![file exists $bit]} {
        set alt [dict get [_dirs] out]/vivado_bits/$bit.bit
        if {[file exists $alt]} { set bit $alt }
    }
    set bit [file normalize $bit]
    _need $bit
    if {[catch {open_hw_manager}]} { catch {open_hw} }
    catch {connect_hw_server}
    open_hw_target
    set dev [lindex [get_hw_devices] 0]
    current_hw_device $dev
    set_property PROGRAM.FILE $bit $dev
    program_hw_devices $dev
    refresh_hw_device $dev
    puts "== programmed $dev with $bit. Open the serial terminal (115200, 8N1) and read the line."
}