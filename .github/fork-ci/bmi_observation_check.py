"""Check that an observation value read through BMI reflects a same-time BMI change of s1.

Usage: python bmi_observation_check.py <libdflowfm.so> <model.mdu> --expect updated|stale

Reads observations/<station>/water_level, raises s1 everywhere by 1 m with set_var (without
advancing the model time), and reads the observation again. With the cache fix the second
value is 1 m higher ("updated"); without it, the second value equals the first ("stale").
"""

import argparse
import ctypes
import sys

STATIONS = ["W1", "W2", "W3", "W4", "W5"]
NAME_LEN = 1024


def c_name(text):
    return ctypes.create_string_buffer(text.encode(), NAME_LEN)


def read_observation(lib, station):
    ptr = ctypes.c_void_p()
    lib.get_var(c_name("observations/" + station + "/water_level"), ctypes.byref(ptr))
    if not ptr.value:
        return None
    return ctypes.c_double.from_address(ptr.value).value


parser = argparse.ArgumentParser()
parser.add_argument("library")
parser.add_argument("mdu")
parser.add_argument("--expect", choices=["updated", "stale"], required=True)
args = parser.parse_args()

lib = ctypes.CDLL(args.library)
lib.initialize.restype = ctypes.c_int
lib.finalize.restype = ctypes.c_int

if lib.initialize(c_name(args.mdu)) != 0:
    print("initialize failed")
    sys.exit(2)

station = None
before = None
for name in STATIONS:
    before = read_observation(lib, name)
    if before is not None:
        station = name
        break
if station is None:
    print("no observation station found")
    sys.exit(2)

shape = (ctypes.c_int * 6)()
lib.get_var_shape(c_name("s1"), shape)
n = shape[0]
s1_ptr = ctypes.c_void_p()
lib.get_var(c_name("s1"), ctypes.byref(s1_ptr))
s1 = (ctypes.c_double * n).from_address(s1_ptr.value)
new_s1 = (ctypes.c_double * n)(*[value + 1.0 for value in s1])
lib.set_var(c_name("s1"), ctypes.cast(new_s1, ctypes.c_void_p))

after = read_observation(lib, station)
lib.finalize()

print("station", station)
print("water level before set_var: %.10f" % before)
print("water level after set_var:  %.10f" % after)

if abs(after - (before + 1.0)) < 1e-6:
    result = "updated"
elif abs(after - before) < 1e-12:
    result = "stale"
else:
    result = "other"
print("result:", result, "(expected: %s)" % args.expect)
sys.exit(0 if result == args.expect else 1)
