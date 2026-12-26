/*
 * SSDT-PORTOFF: take the links of two driverless PCIe devices down for Deep Idle, bring them back on wake.
 *
 * RP05 holds the XMM 7360 WWAN modem (8086:7360) and RP07 the RTS525A card reader (10ec:525a). Neither has
 * a macOS driver. The firmware's Power Engine _DSM calls \GUAM (1) at low power entry (function 5) and
 * \GUAM (0) at exit (function 6), and nothing else calls it. An OpenCore ACPI patch renames only the
 * definition of GUAM in the DSDT to XUAM (14 42 13 47 55 41 4D 09 -> 14 42 13 58 55 41 4D 09), so those two
 * calls land here. DL23 and L23D are the firmware's own per root port L2/L3 entry and exit methods.
 *
 * Needs the matching ACPI > Patch entry (portoff_config.py adds both). Not yet tested on the machine.
 */
DefinitionBlock ("", "SSDT", 2, "S0IX", "PORTOFF", 0x00001000)
{
    External (\XUAM, MethodObj)
    External (\_SB.PC00.RP05.VDID, FieldUnitObj)
    External (\_SB.PC00.RP05.DL23, MethodObj)
    External (\_SB.PC00.RP05.L23D, MethodObj)
    External (\_SB.PC00.RP07.VDID, FieldUnitObj)
    External (\_SB.PC00.RP07.DL23, MethodObj)
    External (\_SB.PC00.RP07.L23D, MethodObj)

    Method (\GUAM, 1, Serialized)
    {
        If (_OSI ("Darwin"))
        {
            If (LEqual (Arg0, One))
            {
                \XUAM (Arg0)
                If (LNotEqual (\_SB.PC00.RP05.VDID, 0xFFFFFFFF))
                {
                    \_SB.PC00.RP05.DL23 ()
                }

                If (LNotEqual (\_SB.PC00.RP07.VDID, 0xFFFFFFFF))
                {
                    \_SB.PC00.RP07.DL23 ()
                }
            }
            Else
            {
                /* L23D does nothing unless DL23 ran on that port (NCB0 flag). */
                If (LNotEqual (\_SB.PC00.RP05.VDID, 0xFFFFFFFF))
                {
                    \_SB.PC00.RP05.L23D ()
                }

                If (LNotEqual (\_SB.PC00.RP07.VDID, 0xFFFFFFFF))
                {
                    \_SB.PC00.RP07.L23D ()
                }

                \XUAM (Arg0)
            }
        }
        Else
        {
            \XUAM (Arg0)
        }
    }
}
