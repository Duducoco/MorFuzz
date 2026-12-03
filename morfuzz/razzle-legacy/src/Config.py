import os

INPUT_SEED = []
OUTPUT_TARGET = None
RUN_ON_SPIKE = False
INDENT = "{:4s}".format(" ")
DETAIL = True
XLEN = 64
MAGIC_JUMP_CNT = 0
MAGIC_JUMP_LIMIT = 3
CASE_N = 10
ENABLE_MORFUZZ = False
ENABLE_ZK = False
ENABLE_ROCC = False
ENABLE_HYPERVISOR = False
GENFULL = os.environ.get("PRECOV_GENFULL") == "1"
E603 = os.environ.get("PRECOV_E603") == "1"
C910 = os.environ.get("PRECOV_C910") == "1"
ROCKET = os.environ.get("PRECOV_ROCKET") == "1"
