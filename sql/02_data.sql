-- PumpOrDump : données de départ
-- Tout est dans une transaction : now() a la même valeur partout,
-- et si une ligne plante, rien n'est inséré.
BEGIN;

-- On vide tout et on remet les compteurs d'id à 1 : le script est rejouable
TRUNCATE mouvement, ordre, position, cotation, token, portefeuille, utilisateur RESTART IDENTITY;

-- 1. Utilisateurs : les comptes de test + 20 joueurs générés
INSERT INTO utilisateur (pseudo, role, bot, date_inscription) VALUES
    ('admin',      'admin',    false, now() - interval '1 hour'),
    ('analyste',   'analyste', false, now() - interval '1 hour'),
    ('paperhands', 'joueur',   true,  now() - interval '1 hour'),
    ('whale_42',   'joueur',   true,  now() - interval '1 hour'),
    ('degen_sam',  'joueur',   true,  now() - interval '1 hour');

-- joueur_01, joueur_02, ... joueur_20
INSERT INTO utilisateur (pseudo, role, date_inscription)
SELECT 'joueur_' || lpad(n::text, 2, '0'), 'joueur', now() - interval '1 hour'
FROM generate_series(1, 20) AS n;

-- 2. Un portefeuille par joueur, avec le bonus de bienvenue de 1 000 $
INSERT INTO portefeuille (utilisateur_id, solde)
SELECT id, 1000 FROM utilisateur WHERE role = 'joueur';

INSERT INTO mouvement (portefeuille_id, montant, type, horodatage)
SELECT p.id, 1000, 'bonus', u.date_inscription
FROM portefeuille p
JOIN utilisateur u ON u.id = p.utilisateur_id;

-- 3. Tokens
INSERT INTO token (nom, symbole, volatilite, prix_initial, date_creation) VALUES
    ('Pepe Rocket', 'PEPE',  0.0150, 0.42,   now() - interval '30 minutes'),
    ('Moon Doge',   'MDOGE', 0.0250, 0.0031, now() - interval '30 minutes'),
    ('Rug Inu',     'RUGI',  0.0350, 12.5,   now() - interval '30 minutes'),
    ('Banana Coin', 'BNNA',  0.0100, 1.8,    now() - interval '30 minutes'),
    ('Turbo Frog',  'TFROG', 0.0200, 250,    now() - interval '30 minutes'),
    ('Shiba Laser', 'SLSR',  0.0300, 0.075,  now() - interval '30 minutes');

-- 4. Cotations : 30 minutes d'historique, un prix par seconde et par token
-- Marche aléatoire : prix = prix_initial × e^(somme des petits pas au hasard)
--   random_normal()  : nombre au hasard autour de 0 (PostgreSQL 16+)
--   SUM(...) OVER    : somme cumulée des pas, seconde après seconde
INSERT INTO cotation (token_id, prix, volume, horodatage)
SELECT t.id,
       t.prix_initial * exp(SUM(t.volatilite * random_normal()) OVER (PARTITION BY t.id ORDER BY s.n)),
       round((random() * 80)::numeric, 2),
       now() - interval '30 minutes' + s.n * interval '1 second'
FROM token t
CROSS JOIN generate_series(0, 1799) AS s(n);

-- 5. Historique de trades déjà terminés : 10 par joueur
-- Un trade = un achat puis une revente totale quelques minutes plus tard,
-- aux prix des cotations de ces secondes-là (RG2).
-- On prépare tout dans une table temporaire, puis on remplit les vraies tables.
CREATE TEMP TABLE trade ON COMMIT DROP AS
WITH tirage AS (
    SELECT u.id                                        AS utilisateur_id,
           1 + floor(random() * 6)::int                AS token_id,    -- un des 6 tokens
           round((20 + random() * 80)::numeric, 2)     AS mise,        -- entre 20 et 100 $
           floor(random() * 1500)::int                 AS sec_achat,   -- seconde de l'achat
           10 + floor(random() * 290)::int             AS duree        -- gardé 10 s à 5 min
    FROM utilisateur u
    CROSS JOIN generate_series(1, 10)
    WHERE u.role = 'joueur'
)
SELECT t.utilisateur_id,
       t.token_id,
       t.mise,
       ca.prix                                AS prix_achat,
       ca.horodatage                          AS date_achat,
       cv.prix                                AS prix_vente,
       cv.horodatage                          AS date_vente,
       t.mise / ca.prix                       AS quantite,
       round(t.mise / ca.prix * cv.prix, 2)   AS montant_vente,
       -- on réserve les id à l'avance pour relier position, ordres et mouvements
       nextval('position_id_seq')             AS position_id,
       nextval('ordre_id_seq')                AS ordre_achat_id,
       nextval('ordre_id_seq')                AS ordre_vente_id
FROM tirage t
JOIN cotation ca ON ca.token_id = t.token_id
                AND ca.horodatage = now() - interval '30 minutes' + t.sec_achat * interval '1 second'
JOIN cotation cv ON cv.token_id = t.token_id
                AND cv.horodatage = now() - interval '30 minutes' + (t.sec_achat + t.duree) * interval '1 second';

-- Positions : toutes fermées (quantite et cout restent à 0)
INSERT INTO position (id, utilisateur_id, token_id, statut, date_ouverture, date_fermeture)
SELECT position_id, utilisateur_id, token_id, 'fermee', date_achat, date_vente
FROM trade;

-- Ordres d'achat
INSERT INTO ordre (id, position_id, sens, quantite, prix, montant, horodatage)
SELECT ordre_achat_id, position_id, 'achat', quantite, prix_achat, mise, date_achat
FROM trade;

-- Ordres de vente (cout_vendu = ce que ces tokens avaient coûté)
INSERT INTO ordre (id, position_id, sens, quantite, prix, montant, cout_vendu, horodatage)
SELECT ordre_vente_id, position_id, 'vente', quantite, prix_vente, montant_vente, mise, date_vente
FROM trade;

-- Mouvements : un débit par achat, un crédit par vente
INSERT INTO mouvement (portefeuille_id, ordre_id, montant, type, horodatage)
SELECT p.id, t.ordre_achat_id, -t.mise, 'achat', t.date_achat
FROM trade t JOIN portefeuille p ON p.utilisateur_id = t.utilisateur_id
UNION ALL
SELECT p.id, t.ordre_vente_id, t.montant_vente, 'vente', t.date_vente
FROM trade t JOIN portefeuille p ON p.utilisateur_id = t.utilisateur_id;

-- Le solde = la somme de tous les mouvements du portefeuille
UPDATE portefeuille p
SET solde = (SELECT sum(m.montant) FROM mouvement m WHERE m.portefeuille_id = p.id);

COMMIT;

-- Petit récapitulatif
SELECT 'utilisateur' AS table_, count(*) FROM utilisateur
UNION ALL SELECT 'portefeuille', count(*) FROM portefeuille
UNION ALL SELECT 'token',        count(*) FROM token
UNION ALL SELECT 'cotation',     count(*) FROM cotation
UNION ALL SELECT 'position',     count(*) FROM position
UNION ALL SELECT 'ordre',        count(*) FROM ordre
UNION ALL SELECT 'mouvement',    count(*) FROM mouvement;
