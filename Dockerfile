# InterSystems Supply Chain Orchestrator Community Edition 2026.1-1.7.3
FROM containers.intersystems.com/intersystems/supplychainorchestrator-community:2026.1-1.7.3

USER root
RUN mkdir -p /opt/rushcommand/src /opt/rushcommand/web /opt/rushcommand/docs /opt/rushcommand/scripts /opt/rushcommand/dataset /opt/rushcommand/custom-dataset \
    && chown -R 51773:51773 /opt/rushcommand

USER irisowner
WORKDIR /opt/rushcommand

COPY --chown=51773:51773 module.xml /opt/rushcommand/module.xml
COPY --chown=51773:51773 iris.script /opt/rushcommand/iris.script
COPY --chown=51773:51773 src/ /opt/rushcommand/src/
COPY --chown=51773:51773 web/ /opt/rushcommand/web/
COPY --chown=51773:51773 docs/ /opt/rushcommand/docs/
COPY --chown=51773:51773 scripts/ /opt/rushcommand/scripts/

# Compile ObjectScript + Embedded Python classes and register /api/rushcommand during image build
RUN iris start IRIS \
    && iris session IRIS < /opt/rushcommand/iris.script \
    && iris stop IRIS quietly
