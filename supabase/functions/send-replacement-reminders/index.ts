import { handleDispatch } from "./worker.ts";

Deno.serve((request) => handleDispatch(request, (key) => Deno.env.get(key), fetch));
