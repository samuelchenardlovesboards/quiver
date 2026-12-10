"""Builds mockup/sync/index.html from src.html, pulling the stylesheet from mockup/index.html.
Usage: python3 scripts/build_sync_mockup.py mockup/sync/src.html mockup/index.html mockup/sync/index.html"""
import re,sys
src,mock,out=sys.argv[1:4]
css=re.search(r"<style>\n(.*?)</style>",open(mock).read(),re.S).group(1)
css="/* Imported from quiver/mockup/index.html by build_sync.py; edit it there. */\n"+css
open(out,"w").write(open(src).read().replace("/*QUIVER_CSS*/",css))
