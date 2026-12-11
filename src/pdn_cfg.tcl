# Copyright 2025 LibreLane Contributors
#
# Adapted from OpenLane
#
# Copyright 2020-2022 Efabless Corporation
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl
set_global_connections
add_global_connection -net VGND -inst_pattern {^u_vmon$} -pin_pattern {^VSS$} -ground
global_connect

# eFuse experiment: Metal4 power ports of all macros, as {net x1 x2} in DBU.
# A port is a group of Metal4 boxes of one LEF PORT whose x ranges overlap and
# that together run the macro height; x1-x2 is the range common to all of them.
proc efx_macro_ports {} {
    set block [ord::get_db_block]
    set out {}
    foreach inst [$block getInsts] {
        set m [$inst getMaster]
        if {![$m isBlock]} { continue }
        if {[$inst getOrient] ne "R0"} {
            error "efuse experiment: macro [$inst getName] must be placed with orientation N"
        }
        lassign [$inst getLocation] ox oy
        set h [$m getHeight]
        foreach mt [$m getMTerms] {
            switch -- [$mt getSigType] {
                POWER { set net VPWR }
                GROUND { set net VGND }
                default { continue }
            }
            foreach mp [$mt getMPins] {
                set boxes {}
                foreach g [$mp getGeometry] {
                    if {[[$g getTechLayer] getName] ne "Metal4"} { continue }
                    lappend boxes [list [$g xMin] [$g xMax] [$g yMin] [$g yMax]]
                }
                set groups {}
                foreach b [lsort -integer -index 0 $boxes] {
                    lassign $b bx1 bx2 by1 by2
                    if {[llength $groups] && $bx1 < [lindex $groups end 4]} {
                        lassign [lindex $groups end] gx1 gx2 gy1 gy2 ux2
                        set groups [lreplace $groups end end [list [expr {max($gx1, $bx1)}] [expr {min($gx2, $bx2)}] \
                            [expr {min($gy1, $by1)}] [expr {max($gy2, $by2)}] [expr {max($ux2, $bx2)}]]]
                    } else {
                        lappend groups [list $bx1 $bx2 $by1 $by2 $bx2]
                    }
                }
                foreach g $groups {
                    lassign $g gx1 gx2 gy1 gy2
                    if {$gy1 > 0 || $gy2 < $h || $gx2 <= $gx1} { continue }
                    lappend out [list $net [expr {$ox + $gx1}] [expr {$ox + $gx2}] [$inst getName]]
                }
            }
        }
    }
    return $out
}

# one full-height strap per macro power port, drawn over the port
proc efx_add_port_straps {arg_list} {
    set block [ord::get_db_block]
    set core [$block getCoreArea]
    set dbu [[ord::get_db_tech] getDbUnitsPerMicron]
    foreach p [efx_macro_ports] {
        lassign $p net x1 x2 iname
        set w [expr {($x2 - $x1) / double($dbu)}]
        set off [expr {(($x1 + $x2) / 2.0 - [$core xMin]) / $dbu}]
        puts "efuse experiment: $iname port strap $net x [expr {$x1 / double($dbu)}]-[expr {$x2 / double($dbu)}] (offset $off width $w)"
        add_pdn_stripe \
            -grid stdcell_grid \
            -layer $::env(PDN_VERTICAL_LAYER) \
            -width $w \
            -pitch [expr {[$core dx] / double($dbu)}] \
            -offset $off \
            -spacing $::env(PDN_VSPACING) \
            -number_of_straps 1 \
            -nets $net \
            {*}$arg_list
    }
}

set secondary []
foreach vdd $::env(VDD_NETS) gnd $::env(GND_NETS) {
    if { $vdd != $::env(VDD_NET)} {
        lappend secondary $vdd

        set db_net [[ord::get_db_block] findNet $vdd]
        if {$db_net == "NULL"} {
            set net [odb::dbNet_create [ord::get_db_block] $vdd]
            $net setSpecial
            $net setSigType "POWER"
        }
    }

    if { $gnd != $::env(GND_NET)} {
        lappend secondary $gnd

        set db_net [[ord::get_db_block] findNet $gnd]
        if {$db_net == "NULL"} {
            set net [odb::dbNet_create [ord::get_db_block] $gnd]
            $net setSpecial
            $net setSigType "GROUND"
        }
    }
}

set_voltage_domain -name CORE -power $::env(VDD_NET) -ground $::env(GND_NET) \
    -secondary_power $secondary



if { $::env(PDN_MULTILAYER) == 1 } {

    set arg_list [list]
    if { $::env(PDN_ENABLE_PINS) } {
        lappend arg_list -pins "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"
    }

    define_pdn_grid \
        -name stdcell_grid \
        -starts_with POWER \
        -voltage_domain CORE \
        {*}$arg_list

    set arg_list [list]
    append_if_equals arg_list PDN_EXTEND_TO "core_ring" -extend_to_core_ring
    append_if_equals arg_list PDN_EXTEND_TO "boundary" -extend_to_boundary

    add_pdn_stripe \
        -grid stdcell_grid \
        -layer $::env(PDN_VERTICAL_LAYER) \
        -width $::env(PDN_VWIDTH) \
        -pitch $::env(PDN_VPITCH) \
        -offset $::env(PDN_VOFFSET) \
        -spacing $::env(PDN_VSPACING) \
        -starts_with POWER \
        {*}$arg_list

    add_pdn_stripe \
        -grid stdcell_grid \
        -layer $::env(PDN_HORIZONTAL_LAYER) \
        -width $::env(PDN_HWIDTH) \
        -pitch $::env(PDN_HPITCH) \
        -offset $::env(PDN_HOFFSET) \
        -spacing $::env(PDN_HSPACING) \
        -starts_with POWER \
        {*}$arg_list

    add_pdn_connect \
        -grid stdcell_grid \
        -layers "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"
} else {

    set arg_list [list]
    if { $::env(PDN_ENABLE_PINS) } {
        lappend arg_list -pins "$::env(PDN_VERTICAL_LAYER)"
    }

    define_pdn_grid \
        -name stdcell_grid \
        -starts_with POWER \
        -voltage_domain CORE \
        {*}$arg_list

    set arg_list [list]
    append_if_equals arg_list PDN_EXTEND_TO "core_ring" -extend_to_core_ring
    append_if_equals arg_list PDN_EXTEND_TO "boundary" -extend_to_boundary

    add_pdn_stripe \
        -grid stdcell_grid \
        -layer $::env(PDN_VERTICAL_LAYER) \
        -width $::env(PDN_VWIDTH) \
        -pitch $::env(PDN_VPITCH) \
        -offset $::env(PDN_VOFFSET) \
        -spacing $::env(PDN_VSPACING) \
        -starts_with POWER \
        {*}$arg_list

    efx_add_port_straps $arg_list
}

# Adds the standard cell rails if enabled.
if { $::env(PDN_ENABLE_RAILS) == 1 } {
    add_pdn_stripe \
        -grid stdcell_grid \
        -layer $::env(PDN_RAIL_LAYER) \
        -width $::env(PDN_RAIL_WIDTH) \
        -followpins

    add_pdn_connect \
        -grid stdcell_grid \
        -layers "$::env(PDN_RAIL_LAYER) $::env(PDN_VERTICAL_LAYER)"
}


# Adds the core ring if enabled.
if { $::env(PDN_CORE_RING) == 1 } {
    if { $::env(PDN_MULTILAYER) == 1 } {
        set arg_list [list]
        append_if_flag arg_list PDN_CORE_RING_ALLOW_OUT_OF_DIE -allow_out_of_die
        append_if_flag arg_list PDN_CORE_RING_CONNECT_TO_PADS -connect_to_pads
        append_if_equals arg_list PDN_EXTEND_TO "boundary" -extend_to_boundary

        set pdn_core_vertical_layer $::env(PDN_VERTICAL_LAYER)
        set pdn_core_horizontal_layer $::env(PDN_HORIZONTAL_LAYER)

        if { [info exists ::env(PDN_CORE_VERTICAL_LAYER)] } {
            set pdn_core_vertical_layer $::env(PDN_CORE_VERTICAL_LAYER)
        }

        if { [info exists ::env(PDN_CORE_HORIZONTAL_LAYER)] } {
            set pdn_core_horizontal_layer $::env(PDN_CORE_HORIZONTAL_LAYER)
        }

        add_pdn_ring \
            -grid stdcell_grid \
            -layers "$pdn_core_vertical_layer $pdn_core_horizontal_layer" \
            -widths "$::env(PDN_CORE_RING_VWIDTH) $::env(PDN_CORE_RING_HWIDTH)" \
            -spacings "$::env(PDN_CORE_RING_VSPACING) $::env(PDN_CORE_RING_HSPACING)" \
            -core_offset "$::env(PDN_CORE_RING_VOFFSET) $::env(PDN_CORE_RING_HOFFSET)" \
            {*}$arg_list

        if { [info exists ::env(PDN_CORE_VERTICAL_LAYER)] } {
            add_pdn_connect \
                -grid stdcell_grid \
                -layers "$::env(PDN_CORE_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"
        }

        if { [info exists ::env(PDN_CORE_HORIZONTAL_LAYER)] } {
            add_pdn_connect \
                -grid stdcell_grid \
                -layers "$::env(PDN_CORE_HORIZONTAL_LAYER) $::env(PDN_VERTICAL_LAYER)"
        }

        if { [info exists ::env(PDN_CORE_VERTICAL_LAYER)] && [info exists ::env(PDN_CORE_HORIZONTAL_LAYER)] } {
            add_pdn_connect \
                -grid stdcell_grid \
                -layers "$::env(PDN_CORE_VERTICAL_LAYER) $::env(PDN_CORE_HORIZONTAL_LAYER)"
        }

    } else {
        throw APPLICATION "PDN_CORE_RING cannot be used when PDN_MULTILAYER is set to false."
    }
}

# eFuse experiment: no macro grid. The eFuse macros have their VDD/VSS pins on
# Metal4, the top layer a TT tile may use, so there is no layer above them to
# strap with (the default macro grid wants Metal4-Metal5 and fails with
# PDN-0232/0233). Instead every Metal4 power port of every macro (a stripe
# running the macro height) gets its own full-height VPWR/VGND strap drawn
# right over it (efx_add_port_straps above), so all ports are tied to the
# tile supplies in metal, not only through the substrate. The regular stripe
# pairs (FP_PDN_VOFFSET/VPITCH in config.json) are kept clear of the macros.
# pdngen may cut a strap over a macro where it comes within about 2.2 um of
# another net's pin, and the TT pin check needs every power pin to run the
# full tile height, so after pdngen a cut strap over a macro is put back at
# full height and its pin shape is replaced to match.

proc efx_extend_cut_stripes {} {
    set block [ord::get_db_block]
    set tech [ord::get_db_tech]
    set m4 [$tech findLayer Metal4]
    set macros {}
    foreach inst [$block getInsts] {
        if {[[$inst getMaster] isBlock]} {
            set bb [$inst getBBox]
            lappend macros [list [$bb xMin] [$bb xMax]]
        }
    }
    foreach n {VPWR VGND} {
        set net [$block findNet $n]
        set ylo {}
        set yhi {}
        set over [dict create]
        foreach w [$net getSWires] {
            foreach b [$w getWires] {
                if {[$b isVia]} { continue }
                if {[[$b getTechLayer] getName] ne "Metal4"} { continue }
                set y1 [$b yMin]
                set y2 [$b yMax]
                if {$ylo eq {} || $y1 < $ylo} { set ylo $y1 }
                if {$yhi eq {} || $y2 > $yhi} { set yhi $y2 }
                set hit 0
                foreach mb $macros {
                    lassign $mb mx1 mx2
                    if {[$b xMax] > $mx1 && [$b xMin] < $mx2} { set hit 1 }
                }
                if {$hit} {
                    dict lappend over [$b xMin] [list [$b xMax] $y1 $y2]
                }
            }
        }
        set sw [lindex [$net getSWires] 0]
        set bt [$block findBTerm $n]
        dict for {x1 pieces} $over {
            # covered y range from the bottom, over the pieces of this strap
            set x2 $x1
            set top $ylo
            foreach p [lsort -integer -index 1 $pieces] {
                lassign $p px2 y1 y2
                set x2 [expr {max($x2, $px2)}]
                if {$y1 <= $top} { set top [expr {max($top, $y2)}] }
            }
            if {$top >= $yhi} {
                puts "efuse experiment: $n Metal4 strap at x $x1-$x2 is full height"
                continue
            }
            odb::dbSBox_create $sw $m4 $x1 $ylo $x2 $yhi STRIPE
            set done 0
            foreach bp [$bt getBPins] {
                set boxes {}
                set hit 0
                foreach bx [$bp getBoxes] {
                    if {[[$bx getTechLayer] getName] eq "Metal4" && [$bx xMin] == $x1} {
                        set hit 1
                        continue
                    }
                    lappend boxes [list [[$bx getTechLayer] getName] [$bx xMin] [$bx yMin] [$bx xMax] [$bx yMax]]
                }
                if {!$hit} { continue }
                if {!$done} {
                    lappend boxes [list Metal4 $x1 $ylo $x2 $yhi]
                    set done 1
                }
                set st [$bp getPlacementStatus]
                odb::dbBPin_destroy $bp
                if {![llength $boxes]} { continue }
                set nbp [odb::dbBPin_create $bt]
                foreach r $boxes {
                    lassign $r ln p1 p2 p3 p4
                    odb::dbBox_create $nbp [$tech findLayer $ln] $p1 $p2 $p3 $p4
                }
                $nbp setPlacementStatus $st
            }
            puts "efuse experiment: $n Metal4 strap at x $x1-$x2 restored to y $ylo-$yhi (pin [expr {$done ? {replaced} : {not found}}])"
        }
    }
}

# pump eFuse: VPROG runs from the pump macro to the fuse macro and has no tile pin. It is
# drawn here as one special wire on the pins' layer (Metal3, never Metal5): a bar from the far
# edge of one pin to the far edge of the other, over the y range the two pins share. The net is
# marked special so the signal router leaves it alone. Detailed placement treats any special
# Metal2/Metal3 box that is not wider than tall as a blockage for cells under it (DPL-0010 on
# the macros), so the bar is cut into horizontal strips that abut.

proc efx_pin_box {inst_name pin} {
    set block [ord::get_db_block]
    set inst [$block findInst $inst_name]
    if {$inst eq "NULL"} { error "pump efuse: no instance $inst_name" }
    set it [$inst findITerm $pin]
    if {$it eq "NULL"} { error "pump efuse: $inst_name has no pin $pin" }
    set layer {}
    foreach mp [[$it getMTerm] getMPins] {
        foreach g [$mp getGeometry] {
            set layer [[$g getTechLayer] getName]
        }
    }
    set b [$it getBBox]
    return [list $it $layer [$b xMin] [$b yMin] [$b xMax] [$b yMax]]
}

proc efx_vprog_wire {} {
    set block [ord::get_db_block]
    set tech [ord::get_db_tech]
    set dbu [$tech getDbUnitsPerMicron]
    lassign [efx_pin_box u_efuse VPROG] ita la ax1 ay1 ax2 ay2
    lassign [efx_pin_box u_pump VPROG] itb lb bx1 by1 bx2 by2
    if {$la ne $lb} { error "pump efuse: VPROG pins on $la and $lb" }
    if {$la eq "Metal5"} { error "pump efuse: VPROG pin on Metal5" }
    set x1 [expr {min($ax1, $bx1)}]
    set x2 [expr {max($ax2, $bx2)}]
    set ylo [expr {max($ay1, $by1)}]
    set yhi [expr {min($ay2, $by2)}]
    if {$yhi <= $ylo} { error "pump efuse: VPROG pins do not face each other (y $ay1-$ay2 and $by1-$by2)" }
    set net [$ita getNet]
    if {$net eq "NULL" || $net ne [$itb getNet]} { error "pump efuse: VPROG pins are not on one net" }
    set layer [$tech findLayer $la]
    set w [expr {$x2 - $x1}]
    set h [expr {$yhi - $ylo}]
    set n [expr {int(ceil($h / (0.8 * $w)))}]
    $net setSpecial
    $ita setSpecial
    $itb setSpecial
    set sw [odb::dbSWire_create $net ROUTED]
    for {set k 0} {$k < $n} {incr k} {
        set y1 [expr {$ylo + $h * $k / $n}]
        set y2 [expr {$ylo + $h * ($k + 1) / $n}]
        odb::dbSBox_create $sw $layer $x1 $y1 $x2 $y2 STRIPE
    }
    puts "pump efuse: VPROG net [$net getName] on $la, x [expr {$x1 / double($dbu)}]-[expr {$x2 / double($dbu)}] y [expr {$ylo / double($dbu)}]-[expr {$yhi / double($dbu)}] ([expr {$h / double($dbu)}] um wide), $n strip(s)"
}

# VPROG/3 monitor (u_vmon): VPROG from the bar by a Metal3 spine in the channel between the
# fuse array and the pump, then east above the pump to the divider's west pin; VMON to the
# analog pin ua[0] by a Metal4 line down a column of the pump with no Metal4 in it and a short
# jog at the die edge. Both nets are special, so the router leaves them alone.

# the template pins are applied after the PDN step, so read a pin box from the DEF template
set ::efx_src_dir [file dirname [file normalize [info script]]]

proc efx_template_pin {name} {
    if {[info exists ::env(FP_DEF_TEMPLATE)]} {
        set t $::env(FP_DEF_TEMPLATE)
    } else {
        set t $::efx_src_dir/../tt/tech/gf180mcuD/def/analog/tt_analog_1x2.def
    }
    set f [open $t]
    set def [read $f]
    close $f
    set i [string first "- $name + NET" $def]
    if {$i < 0} { error "pump efuse: $name not in $t" }
    set blk [string range $def $i [string first ";" $def $i]]
    if {![regexp {LAYER\s+(\S+)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\).*PLACED\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)\s+N\M} $blk -> l x1 y1 x2 y2 px py]} {
        error "pump efuse: cannot read the $name pin from the template"
    }
    if {$l ne "Metal4"} { error "pump efuse: template pin $name on $l" }
    return [list [expr {$px + $x1}] [expr {$py + $y1}] [expr {$px + $x2}] [expr {$py + $y2}]]
}

proc efx_vmon_wires {} {
    set block [ord::get_db_block]
    if {[$block findInst u_vmon] eq "NULL"} { return }
    set tech [ord::get_db_tech]
    set dbu [$tech getDbUnitsPerMicron]
    set m3 [$tech findLayer Metal3]
    set m4 [$tech findLayer Metal4]
    lassign [efx_pin_box u_efuse VPROG] ita la ax1 ay1 ax2 ay2
    lassign [efx_pin_box u_pump VPROG] itb lb bx1 by1 bx2 by2
    lassign [efx_pin_box u_vmon VPROG] itc lc cx1 cy1 cx2 cy2
    if {$lc ne "Metal3"} { error "pump efuse: u_vmon VPROG on $lc" }
    set net [$ita getNet]
    if {$net ne [$itc getNet]} { error "pump efuse: u_vmon VPROG is not on the VPROG net" }
    set e [[[$block findInst u_efuse] getBBox] xMax]
    set p [[[$block findInst u_pump] getBBox] xMin]
    set ptop [[[$block findInst u_pump] getBBox] yMax]
    if {$cy1 <= $ptop} { error "pump efuse: u_vmon VPROG pin is not above the pump" }
    set sx1 [expr {($e + $p) / 2 / 10 * 10 - $dbu}]
    set sx2 [expr {$sx1 + 2 * $dbu}]
    set ylo [expr {max($ay1, $by1)}]
    $itc setSpecial
    set sw [odb::dbSWire_create $net ROUTED]
    odb::dbSBox_create $sw $m3 $sx1 $ylo $sx2 $cy2 STRIPE
    odb::dbSBox_create $sw $m3 $sx1 $cy1 $cx2 $cy2 STRIPE
    puts "pump efuse: u_vmon VPROG spine x [expr {$sx1 / double($dbu)}]-[expr {$sx2 / double($dbu)}] up to y [expr {$cy2 / double($dbu)}], east to x [expr {$cx2 / double($dbu)}]"
    lassign [efx_pin_box u_vmon VMON] itm lm mx1 my1 mx2 my2
    if {$lm ne "Metal4"} { error "pump efuse: u_vmon VMON on $lm" }
    set mnet [$itm getNet]
    set bt [$block findBTerm {ua[0]}]
    if {$bt eq "NULL" || $mnet eq "NULL" || [$bt getNet] ne $mnet} { error "pump efuse: VMON is not on ua\[0\]" }
    lassign [efx_template_pin {ua[0]}] ux1 uy1 ux2 uy2
    $mnet setSpecial
    $itm setSpecial
    set sw [odb::dbSWire_create $mnet ROUTED]
    odb::dbSBox_create $sw $m4 $mx1 $uy1 $mx2 $my2 STRIPE
    set jx2 [expr {$ux2 - $dbu / 2}]
    odb::dbSBox_create $sw $m4 [expr {min($mx1, $ux1)}] $uy1 [expr {max($mx2, $jx2)}] [expr {$uy1 + 2 * $dbu}] STRIPE
    puts "pump efuse: VMON to ua\[0\]: Metal4 x [expr {$mx1 / double($dbu)}]-[expr {$mx2 / double($dbu)}] y [expr {$uy1 / double($dbu)}]-[expr {$my2 / double($dbu)}], jog to x [expr {$jx2 / double($dbu)}] (pin x [expr {$ux1 / double($dbu)}]-[expr {$ux2 / double($dbu)}])"
}

rename pdngen efx_pdngen_orig
proc pdngen {args} {
    efx_pdngen_orig {*}$args
    if {[catch efx_extend_cut_stripes err]} {
        puts "efuse experiment: stripe fix failed: $err"
    }
    efx_vprog_wire
    efx_vmon_wires
}
