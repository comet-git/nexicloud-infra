# Supervision avec Prometheus et mesures sous charge

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
NexiCloud découvre ses pannes quand les clients se plaignent. Une supervision collecte en continu l'état des serveurs et des services : elle permet de voir un problème avant les utilisateurs, et de **prouver** par des chiffres ce qu'une architecture encaisse.

## Mise en œuvre
- CT 140 `supervision` (`.40`, 768 Mo), Prometheus installé sans paquets recommandés (disque lent).
- Agent `prometheus-node-exporter` sur les 9 CT de production (CPU, mémoire, disque, réseau), port 9100 ouvert à la seule supervision.
- HAProxy (version 3.0) a un **exportateur Prometheus intégré** : un petit frontal sur `192.168.1.20:8405/metrics`, ouvert seulement à `.40`, collecté toutes les 5 s. Il donne les requêtes du frontal, les réponses de chaque serveur web, leur état (UP, DOWN, MAINT) et les sessions.
- Configuration vérifiée par `promtool check config` avant chaque rechargement. Résultat : **10 cibles sur 10 `up`**.

## Mesures sous charge (27/11)
Script `bloc-F-metriques.sh` : charge `siege` depuis le CT 130, événements horodatés, puis export des séries Prometheus (`query_range`, pas de 5 s).

| Palier | Débit vu par siege | Débit vu par Prometheus | Disponibilité | Échecs |
|---|---|---|---|---|
| 10 utilisateurs | 822 req/s | cohérent | 100 % | 0 |
| 50 utilisateurs | 913 req/s | cohérent | 100 % | 0 |
| 100 utilisateurs | 1 128 req/s | ≈ 1 100 req/s | 100 % | 0 |

- Les deux mesures (client et serveur) concordent, et chaque serveur web reçoit un tiers des requêtes : les **métriques sont cohérentes**.
- Scénario sous 30 utilisateurs (ajout d'un serveur, panne, retour, retrait) : 177 937 requêtes, 0 échec. Sur les courbes, on voit web-corp2 tomber à 0 puis revenir, et web-corp4 prendre puis rendre sa part.
- Requête PromQL utilisée pour le débit par serveur :
```
sum by (server) (rate(haproxy_server_http_responses_total{proxy="corp_back",code="2xx"}[15s]))
```

## Ce que j'en retiens
- Une mesure n'a de valeur que recoupée : ici, le client (siege) et le serveur (Prometheus) disent la même chose.
- Il faut dire honnêtement ce qu'une mesure prouve : tout tourne sur le même portable, donc ces chiffres prouvent la disponibilité, pas la capacité réelle d'une production.
- Évolution : tableaux de bord Grafana et alertes (Alertmanager), par exemple « un serveur web DOWN depuis plus d'une minute ».
