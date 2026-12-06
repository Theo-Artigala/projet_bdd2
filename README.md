# PumpOrDump

Jeu de trading sur des tokens fictifs dont le prix évolue au hasard : on entre sur un token avec une mise, on choisit quand sortir, on gagne ou on perd selon la variation du prix.


**Vidéo de présentation** : https://www.youtube.com/watch?v=KQpytZdsC7c




## 1. Lancer l'appli

```powershell
npm install
npm run dev
```

Puis ouvrir http://localhost:3000. L'appli se connecte avec le compte **`pod_app`** (mot de passe `pod_app`),
jamais en superutilisateur ni en propriétaire. Pour une autre adresse, créer un fichier `.env.local` :

```
DATABASE_URL=postgres://pod_app:pod_app@localhost:5432/pumpordump
```

Sans base de données, `POD_DAO=memoire` (dans `.env.local`) relance l'ancienne version en mémoire
(données perdues au redémarrage).

## Jouer à plusieurs (tunnel Cloudflare)

```powershell
npm run build
npm start
cloudflared tunnel --url http://localhost:3000
```

Partage l'adresse `https://….trycloudflare.com` affichée : chaque visiteur choisit un pseudo et reçoit 1 000 $.

## Comptes de test

| Compte | Rôle PostgreSQL | Comment s'y connecter |
|---|---|---|
| un nouveau pseudo | `pod_joueur` | écran de connexion : choisir un pseudo (créé par `inscrire_joueur`) |
| `joueur_01` … `joueur_20` | `pod_joueur` | « Mode hôte » (depuis localhost) |
| `paperhands`, `whale_42`, `degen_sam` | `pod_joueur` | bots : ils tradent seuls ; reprenables en « Mode hôte » |
| `admin` | `pod_admin` | « Mode hôte » (depuis localhost uniquement) |
| `analyste` | `pod_analyste` | « Mode hôte » (depuis localhost uniquement) |

Il n'y a pas de mot de passe pour les joueurs : un pseudo suffit, la session est gardée 30 jours dans un cookie.
Les comptes admin et analyste sont refusés pour toute requête qui passe par le tunnel.

## Organisation

```
sql/
  01_schema.sql               7 tables en 3FN, contraintes CHECK / UNIQUE / FK, index
  02_data.sql                 données de test générées (25 comptes, 10 800 cotations, 230 positions)
  03_views.sql                v_token, v_stats_token, v_position (security_invoker), v_activite,
                              vue matérialisée mv_classement
  04_functions_procedures.sql utilisateur_courant, prix_actuel, acheter / vendre (CALL), generer_cotations,
                              inscrire_joueur, rafraichir_classement, requête complexe bougies()
  05_triggers.sql             ordre -> position + solde + journal (AFTER), cohérence des stops (BEFORE),
                              déclenchement des SL / TP à chaque cotation (AFTER)
  06_security.sql             rôles, GRANT / REVOKE, SECURITY DEFINER, RLS activée et forcée
  07_tests.sql                scénarios qui doivent passer / échouer + EXPLAIN ANALYZE de l'index
pumpordump.looping            MCD (Looping)
lib/
  models/                     une classe par entité
  dao/
    UtilisateurDao.js ...     une interface (classe abstraite) par entité
    pg/                       implémentation PostgreSQL (requêtes paramétrées uniquement)
      connexion.js            pool pod_app, transaction par requête, traduction des erreurs
    memoire/                  ancienne implémentation en mémoire (POD_DAO=memoire)
    index.js                  avecDaos(ctx, fn) : choisit l'implémentation
  api.js                      identification de l'utilisateur + accès aux DAO pour les routes
  sessions.js                 jetons de session (cookie)
  moteur.js                   chaque seconde : CALL generer_cotations(), classement toutes les 10 s, bots
app/
  api/*                       routes HTTP : n'appellent QUE les DAO
  */page.js                   écrans : connexion, trading, historique, classement, admin
```

**Règle d'or : aucun SQL en dehors de `lib/dao/pg/`.** Chaque requête HTTP ouvre une transaction au nom de
l'utilisateur connecté : `set_config('role', 'pod_<role>')` (= `SET LOCAL ROLE`) puis
`set_config('app.user_id', id)`. La fonction SQL `utilisateur_courant()` relit cet id, et c'est la RLS qui filtre
les lignes. Les erreurs des procédures et des triggers (`RAISE EXCEPTION`) sont affichées telles quelles au joueur.

| Rôle PostgreSQL | Qui | Peut |
|---|---|---|
| `pod_owner` | propriétaire des objets | ne peut pas se connecter (NOLOGIN) |
| `pod_app` | l'appli | se connecter, puis devenir l'un des rôles ci-dessous ; aucun droit lui-même |
| `pod_joueur` | joueurs et bots | `CALL acheter / vendre`, modifier ses stops, lire SES positions / ordres / mouvements |
| `pod_admin` | l'hôte | créer / suspendre des tokens, lire toutes les positions |
| `pod_analyste` | l'hôte | lecture seule : cours, graphique, classement, stats |
| `pod_moteur` | le serveur | `CALL generer_cotations()`, `CALL rafraichir_classement()` |
| `pod_anonyme` | écran de connexion | lister les comptes, `inscrire_joueur()` |


## Simulation du marché (procédure `generer_cotations`)

Chaque seconde, pour chaque token actif :

- **Prix** : `prix × e^(volatilité × Z)`, avec Z tiré au hasard autour de 0 (`random_normal()`).
- **Volume** : montant aléatoire échangé par le « reste du marché » ; les ordres des joueurs s'y ajoutent dans les bougies.
- **Rug** : probabilité ≈ 1,1 × 10⁻⁴ par seconde (environ 1 token sur 3 meurt dans l'heure), seulement après 2 minutes
  de vie. Le prix chute de 87 à 93 % d'un coup, les positions encore ouvertes sont liquidées, le token est mort.
  `CALL generer_cotations(1)` force un rug (tests, démonstration).
- **Naissance** : nom tiré au hasard (« Turbo Frog »), symbole construit à partir du nom et de l'id (`TUFR7`),
  volatilité de 0,8 % à 4 % par seconde, prix de départ de 0,001 à ~3 000 $.

La version en mémoire (`lib/dao/memoire/marche.js`) a en plus des phases calme / normal / frénésie et un rug qui
dure 5 secondes : une procédure SQL ne garde pas d'état d'une seconde à l'autre, la version SQL est donc plus simple.
