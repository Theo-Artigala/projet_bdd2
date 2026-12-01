-- PumpOrDump : vues et vue matérialisée
-- On supprime puis on recrée : le script est rejouable.
DROP MATERIALIZED VIEW IF EXISTS mv_classement;
DROP VIEW IF EXISTS v_activite, v_position;

-- V_POSITION : une position + ses totaux calculés à partir des ordres
-- Rien de tout ça n'est stocké dans la table position (3FN) : on le recalcule ici.
-- security_invoker = true : la vue s'exécute avec les droits de CELUI QUI L'INTERROGE,
-- donc la RLS de position s'applique : un joueur ne verra que ses propres positions.
CREATE VIEW v_position WITH (security_invoker = true) AS
SELECT p.*,
       u.pseudo,
       t.symbole,
       -- prix moyen des tokens encore détenus
       CASE WHEN p.quantite > 0 THEN p.cout / p.quantite END AS prix_moyen,
       o.prix_moyen_achat,
       COALESCE(o.total_investi, 0)  AS total_investi,
       COALESCE(o.total_recupere, 0) AS total_recupere,
       COALESCE(o.pnl_realise, 0)    AS pnl_realise
FROM position p
JOIN utilisateur u ON u.id = p.utilisateur_id
JOIN token t ON t.id = p.token_id
LEFT JOIN (
    -- les totaux de chaque position, en une seule lecture de la table ordre
    SELECT position_id,
           SUM(montant) FILTER (WHERE sens = 'achat')
             / SUM(quantite) FILTER (WHERE sens = 'achat')            AS prix_moyen_achat,
           SUM(montant) FILTER (WHERE sens = 'achat')                 AS total_investi,
           SUM(montant) FILTER (WHERE sens = 'vente')                 AS total_recupere,
           SUM(montant - cout_vendu) FILTER (WHERE sens = 'vente')    AS pnl_realise
    FROM ordre
    GROUP BY position_id
) o ON o.position_id = p.id;

-- V_ACTIVITE : fil public des derniers trades de tout le monde
-- Volontairement SANS security_invoker : la vue s'exécute avec les droits de son
-- propriétaire, donc elle montre les ordres de TOUS les joueurs malgré la RLS.
-- C'est voulu : on n'expose que des colonnes non sensibles (ni solde, ni position).
CREATE VIEW v_activite AS
SELECT o.id,
       u.pseudo,
       u.bot,
       t.symbole,
       o.sens,
       o.montant,
       o.origine,
       o.horodatage
FROM ordre o
JOIN position p ON p.id = o.position_id
JOIN utilisateur u ON u.id = p.utilisateur_id
JOIN token t ON t.id = p.token_id;

-- MV_CLASSEMENT : le classement des joueurs, calculé à l'avance
-- C'est un calcul lourd (tous les joueurs, toutes les positions, tous les ordres)
-- alors que la page classement est affichée très souvent : on stocke le résultat.
-- Stratégie de rafraîchissement : le moteur du jeu lance toutes les 10 secondes
--   REFRESH MATERIALIZED VIEW CONCURRENTLY mv_classement;
-- CONCURRENTLY : la vue reste lisible pendant le recalcul (il faut un index UNIQUE).
-- Conséquence assumée : le classement peut avoir jusqu'à 10 secondes de retard.
CREATE MATERIALIZED VIEW mv_classement AS
SELECT u.id AS utilisateur_id,
       u.pseudo,
       u.bot,
       pf.solde,
       COUNT(vp.id) FILTER (WHERE vp.statut = 'fermee')       AS nb_trades,
       -- part des trades terminés qui ont rapporté de l'argent (entre 0 et 1)
       ROUND(AVG(CASE WHEN vp.pnl_realise > 0 THEN 1 ELSE 0 END)
             FILTER (WHERE vp.statut = 'fermee'), 2)           AS taux_reussite,
       COALESCE(SUM(vp.pnl_realise), 0)                        AS pnl_total,
       RANK() OVER (ORDER BY COALESCE(SUM(vp.pnl_realise), 0) DESC) AS rang
FROM utilisateur u
JOIN portefeuille pf ON pf.utilisateur_id = u.id
LEFT JOIN v_position vp ON vp.utilisateur_id = u.id
WHERE u.role = 'joueur'
GROUP BY u.id, u.pseudo, u.bot, pf.solde;

-- Index unique obligatoire pour REFRESH ... CONCURRENTLY
CREATE UNIQUE INDEX uq_mv_classement ON mv_classement (utilisateur_id);
