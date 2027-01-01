import relay, { Room as RelayRoom } from "./worker.js";

let starts = 0;

export class Room extends RelayRoom {
  constructor(ctx, env) {
    super(ctx, env);
    starts += 1;
  }
}

export default {
  fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === "/starts") return Response.json(starts);
    if (pathname === "/log") {
      console.log(request.headers.get("Text"));
      return new Response();
    }
    return relay.fetch(request, env);
  },
};
