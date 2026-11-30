# Day 6 · Exercise 3 — Prove it from the packet level

Using `tcpdump` in an **ephemeral container** attached to the Java pod, capture a **successful**
call and a **blocked** call. The point: a NetworkPolicy drops denied packets *before* they reach
the pod, so the blocked call's packets **never show up** in a capture taken on the pod itself.

Policies in effect: `default-deny-ingress` + `allow-python-api-to-java-api` (from Exercise 1).

| Pod | IP |
|---|---|
| java-api (capture target) | 192.168.62.133 |
| python-api (allowed source) | 192.168.62.134 |
| intruder netshoot (blocked source) | 192.168.62.136 |

### How the capture was taken

An ephemeral container shares the target pod's **network namespace**, so `tcpdump` inside it
sees the Java pod's traffic. The reliable way to read its output is to give the debug container
a name and read its **logs** after it exits (a live `attach` to a non-TTY doesn't stream):

```bash
JAVA=$(kubectl get pod -n backend -l app=java-api -o jsonpath='{.items[0].metadata.name}')
kubectl debug -n backend $JAVA -q --container=cap --image=nicolaka/netshoot \
  -- timeout 15 tcpdump -i any -nn -l tcp port 8080
# ...generate traffic (python /relay = allowed, intruder curl = blocked) during the window...
kubectl logs -n backend $JAVA -c cap
```

---

## Successful call — packets arrive (python → java, 192.168.62.134)

A full TCP handshake, the HTTP request, and the `200 OK` response are all visible:

```
listening on any, link-type LINUX_SLL2 (Linux cooked v2), snapshot length 262144 bytes
20:26:29.771048 eth0  In  IP 192.168.62.134.34400 > 192.168.62.133.8080: Flags [S], ...
20:26:29.771067 eth0  Out IP 192.168.62.133.8080 > 192.168.62.134.34400: Flags [S.], ... (SYN-ACK)
20:26:29.771104 eth0  In  IP 192.168.62.134.34400 > 192.168.62.133.8080: Flags [.], ack 1, ...
20:26:29.771213 eth0  In  IP 192.168.62.134.34400 > 192.168.62.133.8080: Flags [P.], ... length 169: HTTP: GET /hello?name=from-python HTTP/1.1
20:26:29.771219 eth0  Out IP 192.168.62.133.8080 > 192.168.62.134.34400: Flags [.], ack 170, ...
20:26:29.772112 eth0  Out IP 192.168.62.133.8080 > 192.168.62.134.34400: Flags [P.], ... length 108: HTTP: HTTP/1.1 200 OK
20:26:29.772207 eth0  In  IP 192.168.62.134.34400 > 192.168.62.133.8080: Flags [.], ack 109, ...
20:26:29.773552 eth0  In  IP 192.168.62.134.34400 > 192.168.62.133.8080: Flags [F.], ... (FIN, clean close)
20:26:29.773761 eth0  Out IP 192.168.62.133.8080 > 192.168.62.134.34400: Flags [F.], ...
```

## Blocked call — nothing arrives (intruder 192.168.62.136)

During the same capture window the intruder fired 8+ calls (each returned `000`). Counting
packets by source IP in the capture:

```
$ kubectl logs -n backend $JAVA -c cap | grep -c '192.168.62.134'   # python (allowed)
24
$ kubectl logs -n backend $JAVA -c cap | grep -c '192.168.62.136'   # intruder (blocked)
0
```

**Zero** packets from the intruder ever reached the Java pod's interface — not even a lone SYN.
(The only other source in the capture is `172.18.0.2`, the node/kubelet doing `/healthz`
readiness probes — expected.)

---

## Why the difference

Calico enforces the policy at the **workload endpoint** — the host side of the veth pair that
connects the pod to the node. For a denied source:

- The intruder's SYN leaves its pod, reaches the node, and Calico's iptables/eBPF rules **drop
  it at the host** before it is delivered into the Java pod's network namespace.
- So `tcpdump` *inside* that namespace sees nothing. The intruder's `curl` just waits and times
  out → `000`.

For the allowed source (`python-api` on 8080), the packet passes the endpoint rules and is
delivered normally — hence the complete handshake + HTTP exchange above.

This is the concrete meaning of "the blocked packets never arrive at the pod": the drop happens
**upstream** of the pod, so from the pod's own vantage point the connection attempt is invisible.

## Takeaways

- A NetworkPolicy **drops**, it does not reject — no RST, no ICMP, just silence → client timeout.
- Enforcement is at the destination's **veth/host boundary**, so a capture on the pod proves
  delivery vs. non-delivery cleanly.
- Read an ephemeral debug container via `kubectl logs -c <name>` after it exits; don't rely on a
  live `attach` streaming to a non-interactive shell.
