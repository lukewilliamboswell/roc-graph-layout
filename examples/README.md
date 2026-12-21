# Example gallery

Select a drawing to open the Roc program that produced it. Run the program
from the repository root with Roc 0.1.0 (or the latest Roc nightly). For
example, this command rewrites [the build pipeline drawing](build_pipeline/output.svg).

```sh
roc examples/build_pipeline/main.roc
```

| Examples | Examples |
| --- | --- |
| [Build pipeline](build_pipeline/main.roc)<br>[![A layered build pipeline](build_pipeline/output.svg)](build_pipeline/main.roc) | [Organization chart](org_chart/main.roc)<br>[![A level-by-level organization chart](org_chart/output.svg)](org_chart/main.roc) |
| [Service ring](service_ring/main.roc)<br>[![A circular service dependency graph](service_ring/output.svg)](service_ring/main.roc) | [Mind map](mind_map/main.roc)<br>[![A radial mind map](mind_map/output.svg)](mind_map/main.roc) |
| [Collaboration network](collab_network/main.roc)<br>[![A force-directed collaboration network](collab_network/output.svg)](collab_network/main.roc) | [Incident blast radius](incident_blast_radius/main.roc)<br>[![A service outage blast-radius graph](incident_blast_radius/output.svg)](incident_blast_radius/main.roc) |
| [Cloud deployment](cloud_deployment/main.roc)<br>[![A cloud deployment with nested infrastructure groups](cloud_deployment/output.svg)](cloud_deployment/main.roc) | [Release workflow](release_workflow/main.roc)<br>[![A release workflow arranged into responsibility lanes](release_workflow/output.svg)](release_workflow/main.roc) |
| [Transit network](transit_network/main.roc)<br>[![A transit network whose drawn distances reflect network distance](transit_network/output.svg)](transit_network/main.roc) | [Mermaid flowchart](mermaid_svg/main.roc)<br>[![Mermaid review workflow](mermaid_svg/output.svg)](mermaid_svg/main.roc) |
| [UML component diagram](uml_component/main.roc)<br>[![A UML component diagram with nested packages](uml_component/output.svg)](uml_component/main.roc) | [UML class diagram](uml_class/main.roc)<br>[![A UML class diagram with shared inheritance routing](uml_class/output.svg)](uml_class/main.roc) |
| [Mermaid conversation](mermaid_sequence/main.roc)<br>[![A Mermaid sequence diagram](mermaid_sequence/output.svg)](mermaid_sequence/main.roc) | [Mermaid database model](mermaid_entity/main.roc)<br>[![A Mermaid entity relationship diagram](mermaid_entity/output.svg)](mermaid_entity/main.roc) |
| [Mermaid class model](mermaid_class/main.roc)<br>[![A Mermaid class diagram](mermaid_class/output.svg)](mermaid_class/main.roc) | [Mermaid lifecycle](mermaid_state/main.roc)<br>[![A Mermaid state diagram](mermaid_state/output.svg)](mermaid_state/main.roc) |

The [grouped flow](grouped_flow/main.roc) prints node, edge and group counts.
For an interactive example, see the [node editor](node_editor/README.md).
To draw your own Mermaid file, run
`roc examples/mermaid_svg/main.roc chart.mmd` from the repository root.
The command replaces [the example SVG](mermaid_svg/output.svg).
