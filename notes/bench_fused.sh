C=C:/Users/matve/AppData/Local/Temp/claude/s/202407324452/scratchpad/chancelm
T="python tools/chancescale/test_gpu.py --chancelm $C/src --model $C/tools/framegen/chancescale_game.npz --dxc C:/VulkanSDK/1.4.363.0/Bin/dxc.exe"
F=shaders/chancescale/chancescale_fused.hlsl
for sz in "180 320" "360 640" "540 960"; do set -- $sz
 for r in 1 2 3; do
  echo "== $1x$2 run$r"
  echo -n "base3   "; $T --h $1 --w $2 --bench 100 | grep -E "mean abs|GPU time" | tr '\n' ' '; echo
  echo -n "A16     "; $T --h $1 --w $2 --bench 100 --shader $F --entries CSMain | grep -E "mean abs|GPU time" | tr '\n' ' '; echo
  echo -n "B16     "; $T --h $1 --w $2 --bench 100 --shader $F --entries CSMain --define TILE_GRAD | grep -E "mean abs|GPU time" | tr '\n' ' '; echo
  echo -n "A8      "; $T --h $1 --w $2 --bench 100 --shader $F --entries CSMain --define GS=8 --group 8 | grep -E "mean abs|GPU time" | tr '\n' ' '; echo
  echo -n "B8      "; $T --h $1 --w $2 --bench 100 --shader $F --entries CSMain --define TILE_GRAD --define GS=8 --group 8 | grep -E "mean abs|GPU time" | tr '\n' ' '; echo
 done
done
