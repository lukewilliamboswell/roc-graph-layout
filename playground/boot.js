const reportFault = error => {
  console.error(error);
  $("error").textContent = error.message;
};

/*ENGINE*/
await mountRocEngineApp({
  ...engineOptions,
  root: $("app"),
  ports: {
    "roc-graph-layout.org/graph": {
      subscribe: (_, {emit: send}) => {
        emit = send;
        queueMicrotask(run);
        return () => { emit = null; };
      }
    },
    "roc-graph-layout.org/render": {command: show}
  },
  onPortFault: reportFault,
  onFault: reportFault
});
