# PumpOrDump

Jeu de trading sur des tokens fictifs dont le prix évolue au hasard : on entre sur un token avec une mise, on choisit quand sortir, on gagne ou on perd selon la variation du prix.

Projet de fin de module « Bases de Données Avancées » (2026-2027). C'est la **base de données** qui est le cœur
du projet ; l'application sert de vitrine. Toute la logique métier est dans PostgreSQL (procédures, triggers,
RLS) ; l'appli n'y accède que par sa couche DAO.

> **Usage d'une IA** : le projet (application, DAO, scripts SQL) a été développé avec l'aide d'une IA
> (Claude Code). Le schéma, les requêtes et les objets SQL ont été relus et expliqués au groupe, script par script.

## 1. Créer la base (PostgreSQL 16 ou plus)

`random_normal()`, utilisé par les scripts, n'existe qu'à partir de PostgreSQL 16.
Les commandes ci-dessous supposent que `psql` est dans le PATH et qu'un serveur tourne sur le port 5432.

S'il n'y a pas encore de serveur (installation « binaires seuls ») :

```powershell
initdb -D C:\pgdata -U postgres -A trust -E UTF8
pg_ctl -D C:\pgdata -l C:\pgdata\pg.log start
```

Puis, depuis le dossier du projet, créer la base et lancer les scripts **dans l'ordre**
(en superutilisateur `postgres` : le script 06 crée les rôles) :

```powershell
createdb -U postgres pumpordump
psql -U postgres -d pumpordump -v ON_ERROR_STOP=1 -f sql/01_schema.sql
psql -U postgres -d pumpordump -v ON_ERROR_STOP=1 -f sql/02_data.sql
psql -U postgres -d pumpordump -v ON_ERROR_STOP=1 -f sql/03_views.sql
psql -U postgres -d pumpordump -v ON_ERROR_STOP=1 -f sql/04_functions_procedures.sql
psql -U postgres -d pumpordump -v ON_ERROR_STOP=1 -f sql/05_triggers.sql
psql -U postgres -d pumpordump -v ON_ERROR_STOP=1 -f sql/06_security.sql
psql -U postgres -d pumpordump -f sql/07_tests.sql
```

Les scripts se rejouent de zéro (01 supprime et recrée tout). On relance toujours **toute la série depuis 01** :
`02_data.sql` lancé seul après `05` déclencherait les triggers sur ses propres insertions.
`07_tests.sql` affiche « OK » pour chaque test et annule tout à la fin (ROLLBACK) : il ne modifie pas les données.

## 2. Lancer l'appli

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

## Règles métier

- **RG1** : un achat doit être couvert par le solde ; le portefeuille est débité.
- **RG2** : le prix de chaque ordre (achat / vente) est imposé par le serveur (dernière cotation).
- **RG3** : chaque ordre met à jour la position (quantité, coût) ; à quantité nulle elle est fermée.
  Le PnL réalisé n'est pas stocké : c'est la somme de `montant − cout_vendu` des ventes.
- **RG4** : pas d'ordre sur un token suspendu ou mort.
- **RG5** : une seule position ouverte par joueur et par token (racheter la renforce).
- **RG6** : stop loss sous le prix actuel, take profit au-dessus.
- **RG7** : à chaque nouvelle cotation, les positions qui touchent leur SL / TP sont vendues du pourcentage choisi (100 % par défaut) ; s'il reste des tokens, ce SL / TP est retiré.
- **RG8** : rug — un token peut s'effondrer d'environ −90 % en quelques secondes ; à la fin, les positions encore ouvertes sont liquidées (origine `rug`) et le token passe `mort`.
- **RG9** : il y a toujours au moins 5 tokens vivants ; d'autres naissent parfois spontanément (jusqu'à 8).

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
