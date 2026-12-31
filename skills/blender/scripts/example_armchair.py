# Complete example: an office armchair (1.05 m high). Copy it as a starting point.
#   blender -b --factory-startup -P example_armchair.py
import math
import os
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True      # no __pycache__ folder left beside the script
sys.path.insert(0, HERE)
from blender_tools import *

# ---- the measurements at the top: adjust here, never in the middle of the code
SEAT_H = 0.47           # seat height of a real office chair: 45 to 50 cm
WIDTH = 0.50
OUTPUT = os.path.join(os.getcwd(), "output")


def armchair():
    clear_scene()
    shell = material("White_Plastic", "D8DADC", rough=0.32)
    fabric = material("Blue_Fabric", "2C4A6B", rough=0.95)
    metal = material("Brushed_Metal", "B8BCC0", metal=1.0, rough=0.3)
    rubber = material("Rubber", "18181A", rough=0.9)
    led = material("Led", "38C8FF", light=6.0)

    # base: 5 branches in a star, a caster at the end of each
    for k in range(5):
        a = math.tau * k / 5
        x, y = 0.30 * math.cos(a), 0.30 * math.sin(a)
        tube("Branch_%d" % k, (0, 0, 0.10), (x, y, 0.075), 0.017, metal)
        ball("Caster_%d" % k, 0.03, (x, y, 0.03), rubber, n=16)
        tube("Axle_%d" % k, (x, y, 0.04), (x, y, 0.08), 0.008, metal, n=8)
    cylinder("Hub", 0.045, 0.07, (0, 0, 0.10), metal, bevel=0.006)
    cylinder("Gas_Lift", 0.022, 0.32, (0, 0, 0.27), metal)
    box("Plate", (0.26, 0.26, 0.04), (0, 0, SEAT_H - 0.075), rubber)

    # shell molded in one piece: seat + back follow the same curve (side view: x forward, z up)
    line = [(0.27, SEAT_H - 0.05), (0.20, SEAT_H - 0.035), (-0.10, SEAT_H - 0.05), (-0.23, SEAT_H + 0.02),
            (-0.28, SEAT_H + 0.20), (-0.31, SEAT_H + 0.45), (-0.35, SEAT_H + 0.58)]
    profile("Shell", line, WIDTH, -0.022, shell)
    cushion("Seat", (0.42, 0.44, 0.08), (0.04, 0, SEAT_H), fabric, rot=(0, 2, 0))
    cushion("Back", (0.06, 0.42, 0.42), (-0.262, 0, SEAT_H + 0.33), fabric, rot=(0, -7, 0))

    for s in (-1, 1):
        tube("Arm_%d" % s, (0.0, s * 0.20, SEAT_H - 0.07), (0.0, s * 0.29, SEAT_H + 0.17), 0.014, metal)
        box("Armrest_%d" % s, (0.26, 0.07, 0.03), (0.02, s * 0.29, SEAT_H + 0.185), rubber, bevel=0.014)
    box("Light", (0.004, 0.10, 0.008), (0.132, 0, SEAT_H - 0.075), led, bevel=0.0)

    export(os.path.join(OUTPUT, "armchair.glb"), "SM_Armchair")


if __name__ == "__main__":
    armchair()
