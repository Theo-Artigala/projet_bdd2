-- PumpOrDump : tests
-- À lancer en superutilisateur après 01 → 06 :  psql -U postgres -d pumpordump -f sql/07_tests.sql
-- Tout se passe dans UNE transaction annulée à la fin (ROLLBACK) : les tests ne laissent
-- aucune trace dans les données. Chaque test affiche « OK » ; au premier échec, tout s'arrête.
--
-- Pour tester un refus, on attrape l'erreur dans un bloc BEGIN ... EXCEPTION :
-- si l'opération passe alors qu'elle aurait dû être refusée, on lève « ÉCHEC ».
\set ON_ERROR_STOP on
BEGIN;

\echo '== 1. Contraintes du schéma (01)'
DO $$ BEGIN
    BEGIN
        INSERT INTO utilisateur (pseudo, role, bot) VALUES ('robot', 'admin', true);
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK  un bot admin est refusé (CHECK bot => joueur)'; RETURN;
    END;
    RAISE EXCEPTION 'ÉCHEC : bot admin accepté';
END $$;

DO $$ BEGIN
    BEGIN
        INSERT INTO utilisateur (pseudo) VALUES ('JOUEUR_01');
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'OK  « JOUEUR_01 » refusé car « joueur_01 » existe (index unique sur lower(pseudo))'; RETURN;
    END;
    RAISE EXCEPTION 'ÉCHEC : pseudo en double accepté';
END $$;

DO $$ BEGIN
    BEGIN
        INSERT INTO position (utilisateur_id, token_id) VALUES (6, 1), (6, 1);
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'OK  deux positions ouvertes sur le même token refusées (RG5, index partiel)'; RETURN;
    END;
    RAISE EXCEPTION 'ÉCHEC : RG5 non respectée';
END $$;

\echo '== 2. Procédures (04) : le joueur joueur_01 (id 6) achète et vend'
SET ROLE pod_joueur;
SELECT set_config('app.user_id', '6', true);

DO $$
DECLARE
    v_solde_avant NUMERIC := (SELECT solde FROM portefeuille);
    v_pos INT;
BEGIN
    CALL acheter(1, 100);
    CALL acheter(1, 50);
    SELECT id INTO v_pos FROM position WHERE token_id = 1 AND statut = 'ouverte';

    IF (SELECT solde FROM portefeuille) = v_solde_avant - 150
       AND (SELECT cout FROM position WHERE id = v_pos) = 150
       AND (SELECT count(*) FROM ordre WHERE position_id = v_pos) = 2 THEN
        RAISE NOTICE 'OK  2 achats : solde -150 $, une seule position de coût 150 $ (RG1, RG3, RG5)';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : achat incohérent';
    END IF;

    CALL vendre(v_pos, 50);
    IF (SELECT cout FROM position WHERE id = v_pos) = 75 THEN
        RAISE NOTICE 'OK  vente de 50 %% : il reste la moitié du coût (RG3)';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : vente partielle incohérente';
    END IF;
END $$;

-- Chaque refus attendu : le message de la procédure est affiché
DO $$
DECLARE
    v_test TEXT;
BEGIN
    FOREACH v_test IN ARRAY ARRAY[
        'CALL acheter(1, 0.5)',          -- montant minimum
        'CALL acheter(1, 999999)',       -- RG1 solde insuffisant
        'CALL acheter(999, 10)',         -- token introuvable
        'CALL vendre(1, 50)',            -- position d''un autre joueur
        format('CALL vendre(%s, 150)',   -- pourcentage invalide
               (SELECT id FROM position WHERE token_id = 1 AND statut = 'ouverte'))
    ] LOOP
        BEGIN
            EXECUTE v_test;
            RAISE EXCEPTION 'ÉCHEC : % aurait dû être refusé', v_test;
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM LIKE 'ÉCHEC%' THEN RAISE; END IF;
            RAISE NOTICE 'OK  % → refusé : %', v_test, SQLERRM;
        END;
    END LOOP;
END $$;
RESET ROLE;

-- RG4 : l'admin suspend le token 2, le joueur ne peut plus l'acheter
SET ROLE pod_admin;
UPDATE token SET statut = 'suspendu' WHERE id = 2;
SET ROLE pod_joueur;
SELECT set_config('app.user_id', '6', true);
DO $$ BEGIN
    BEGIN
        CALL acheter(2, 10);
    EXCEPTION WHEN raise_exception THEN
        RAISE NOTICE 'OK  achat d''un token suspendu → refusé : % (RG4)', SQLERRM; RETURN;
    END;
    RAISE EXCEPTION 'ÉCHEC : RG4 non respectée';
END $$;
RESET ROLE;

\echo '== 3. Triggers (05)'
SET ROLE pod_joueur;
SELECT set_config('app.user_id', '6', true);
DO $$
DECLARE
    v_pos INT := (SELECT id FROM position WHERE token_id = 1 AND statut = 'ouverte');
BEGIN
    -- RG6 (trigger BEFORE UPDATE) : stop loss au-dessus du prix
    BEGIN
        UPDATE position SET stop_loss = prix_actuel(1) * 2, stop_loss_pct = 100 WHERE id = v_pos;
        RAISE EXCEPTION 'ÉCHEC : stop loss incohérent accepté';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM LIKE 'ÉCHEC%' THEN RAISE; END IF;
        RAISE NOTICE 'OK  stop loss au-dessus du prix → refusé : % (RG6)', SQLERRM;
    END;

    -- stop loss correct : vendre 50 % si le prix baisse de 10 %
    UPDATE position SET stop_loss = prix_actuel(1) * 0.9, stop_loss_pct = 50 WHERE id = v_pos;
    RAISE NOTICE 'OK  stop loss à -10 %% posé (50 %% vendus au déclenchement)';
END $$;
RESET ROLE;

-- Le marché baisse de 20 % : la nouvelle cotation déclenche le stop loss (RG7)
INSERT INTO cotation (token_id, prix, horodatage)
VALUES (1, prix_actuel(1) * 0.8, now() + interval '1 second');

DO $$
DECLARE
    v_pos position%ROWTYPE;
BEGIN
    SELECT * INTO v_pos FROM position WHERE utilisateur_id = 6 AND token_id = 1 AND statut = 'ouverte';
    IF v_pos.cout = 37.50 AND v_pos.stop_loss IS NULL
       AND EXISTS (SELECT 1 FROM ordre WHERE position_id = v_pos.id AND origine = 'stop_loss') THEN
        RAISE NOTICE 'OK  stop loss déclenché par la cotation : 50 %% vendus, stop retiré (RG7)';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : RG7 (stop loss)';
    END IF;
END $$;

-- Take profit à 100 % : la position doit se fermer
SET ROLE pod_joueur;
SELECT set_config('app.user_id', '6', true);
UPDATE position SET take_profit = prix_actuel(1) * 1.1, take_profit_pct = 100
WHERE token_id = 1 AND statut = 'ouverte';
RESET ROLE;
INSERT INTO cotation (token_id, prix, horodatage)
VALUES (1, prix_actuel(1) * 1.2, now() + interval '2 seconds');

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM position WHERE utilisateur_id = 6 AND token_id = 1 AND statut = 'ouverte') THEN
        RAISE NOTICE 'OK  take profit à 100 %% : position vendue et fermée (RG7, RG3)';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : RG7 (take profit)';
    END IF;
END $$;

\echo '== 4. Sécurité (06) : droits et RLS'
SET ROLE pod_joueur;
SELECT set_config('app.user_id', '6', true);
DO $$ BEGIN
    IF (SELECT count(DISTINCT utilisateur_id) FROM position) = 1
       AND (SELECT count(*) FROM portefeuille) = 1 THEN
        RAISE NOTICE 'OK  RLS : le joueur ne voit que SES positions et SON portefeuille';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : RLS';
    END IF;
    IF (SELECT count(DISTINCT utilisateur_id) FROM v_activite) > 1 THEN
        RAISE NOTICE 'OK  v_activite (sans security_invoker) montre les trades de tout le monde';
    END IF;
END $$;

DO $$
DECLARE
    v_test TEXT;
BEGIN
    FOREACH v_test IN ARRAY ARRAY[
        'INSERT INTO ordre (position_id, sens, quantite, prix, montant) VALUES (1, ''achat'', 1, 0.0001, 1)',
        'UPDATE portefeuille SET solde = 1000000',
        'UPDATE position SET quantite = 999',
        'CALL generer_cotations()'
    ] LOOP
        BEGIN
            EXECUTE v_test;
            RAISE EXCEPTION 'ÉCHEC : % aurait dû être refusé', v_test;
        EXCEPTION WHEN insufficient_privilege THEN
            RAISE NOTICE 'OK  joueur : % → %', left(v_test, 40), SQLERRM;
        END;
    END LOOP;
END $$;
RESET ROLE;

SET ROLE pod_analyste;
SELECT set_config('app.user_id', '2', true);
DO $$ BEGIN
    PERFORM count(*) FROM v_token;
    PERFORM count(*) FROM mv_classement;
    BEGIN
        PERFORM count(*) FROM position;
        RAISE EXCEPTION 'ÉCHEC : l''analyste lit les positions';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'OK  analyste : lit les cours et le classement, mais pas les positions';
    END;
END $$;
RESET ROLE;

\echo '== 5. Marché (04) : rug forcé et naissances (RG8, RG9) par le moteur'
SET ROLE pod_moteur;
CALL generer_cotations(1);          -- probabilité de rug = 1 : tous les tokens actifs meurent
CALL rafraichir_classement();
RESET ROLE;

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM position p JOIN token t ON t.id = p.token_id
                   WHERE t.statut = 'mort' AND p.statut = 'ouverte')
       AND (SELECT count(*) FROM token WHERE statut <> 'mort') >= 5 THEN
        RAISE NOTICE 'OK  rug : positions liquidées, tokens morts remplacés (au moins 5 vivants)';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : RG8 / RG9';
    END IF;
END $$;

\echo '== 6. Cohérence globale'
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM portefeuille pf
                   WHERE pf.solde <> (SELECT sum(m.montant) FROM mouvement m WHERE m.portefeuille_id = pf.id)) THEN
        RAISE NOTICE 'OK  chaque solde est égal à la somme de ses mouvements';
    ELSE
        RAISE EXCEPTION 'ÉCHEC : un solde ne correspond pas à ses mouvements';
    END IF;
END $$;

\echo '== 7. Requête complexe : 3 dernières bougies de 60 s du token 3'
SELECT debut, round(ouverture, 4) AS ouverture, round(haut, 4) AS haut,
       round(bas, 4) AS bas, round(cloture, 4) AS cloture, volume
FROM bougies(3, 60, 3);

\echo '== 8. Index : EXPLAIN ANALYZE de la recherche du dernier prix (fonction prix_actuel)'
\echo '-- AVEC l''index idx_cotation_token_date : lecture directe de la bonne ligne'
EXPLAIN ANALYZE
SELECT prix FROM cotation WHERE token_id = 3 ORDER BY horodatage DESC LIMIT 1;

\echo '-- SANS l''index (supprimé dans la transaction, rétabli par le ROLLBACK) : toute la table est lue puis triée'
DROP INDEX idx_cotation_token_date;
EXPLAIN ANALYZE
SELECT prix FROM cotation WHERE token_id = 3 ORDER BY horodatage DESC LIMIT 1;

ROLLBACK;
\echo '== Tous les tests sont passés (et annulés par le ROLLBACK)'
