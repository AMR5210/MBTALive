# Architecture diagram

`architecture.png` is generated from code by [`diagram.py`](diagram.py) using the
[`diagrams`](https://diagrams.mingrammer.com/) library (rendered via Graphviz), so
the diagram is version-controlled and regenerates whenever the system changes.

## Regenerate

```bash
python3 -m venv venv && source venv/bin/activate
pip install diagrams          # needs Graphviz: `brew install graphviz`
python diagram.py             # writes architecture.png next to this file
```

It's embedded in the top-level README:

```markdown
![MBTALive architecture](mbtalive-platform/docs/architecture/architecture.png)
```
