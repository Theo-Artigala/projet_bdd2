-- PumpOrDump : sécurité (rôles, droits, RLS)



DO $$
DECLARE
    v_role TEXT;
BEGIN
    FOREACH v_role IN ARRAY ARRAY['pod_owner', 'pod_joueur', 'pod_admin', 'pod_analyste', 'pod_moteur', 'pod_anonyme'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_role) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', v_role);
        END IF;
    END LOOP;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pod_app') THEN
        CREATE ROLE pod_app LOGIN NOINHERIT PASSWORD 'pod_app';
    END IF;
END;
$$;

-- pod_app a le droit de « devenir » chacun des rôles applicatifs (mais pas pod_owner)
GRANT pod_joueur, pod_admin, pod_analyste, pod_moteur, pod_anonyme TO pod_app;

-- 2. PROPRIÉTAIRE : tous les objets appartiennent à pod_owner
-- (les séquences des colonnes SERIAL suivent leur table automatiquement)
ALTER TABLE utilisateur  OWNER TO pod_owner;
ALTER TABLE portefeuille OWNER TO pod_owner;
ALTER TABLE token        OWNER TO pod_owner;
ALTER TABLE cotation     OWNER TO pod_owner;
ALTER TABLE position     OWNER TO pod_owner;
ALTER TABLE ordre        OWNER TO pod_owner;
ALTER TABLE mouvement    OWNER TO pod_owner;

ALTER VIEW v_token       OWNER TO pod_owner;
ALTER VIEW v_stats_token OWNER TO pod_owner;
ALTER VIEW v_position    OWNER TO pod_owner;
ALTER VIEW v_activite    OWNER TO pod_owner;
ALTER MATERIALIZED VIEW mv_classement OWNER TO pod_owner;

-- ROUTINE = fonction ou procédure
ALTER ROUTINE utilisateur_courant()                 OWNER TO pod_owner;
ALTER ROUTINE prix_actuel(INT)                      OWNER TO pod_owner;
ALTER ROUTINE executer_vente(INT, INT, TEXT)        OWNER TO pod_owner;
ALTER ROUTINE acheter(INT, NUMERIC)                 OWNER TO pod_owner;
ALTER ROUTINE vendre(INT, INT)                      OWNER TO pod_owner;
ALTER ROUTINE generer_cotations(NUMERIC)            OWNER TO pod_owner;
ALTER ROUTINE creer_token()                         OWNER TO pod_owner;
ALTER ROUTINE bougies(INT, INT, INT)                OWNER TO pod_owner;
ALTER ROUTINE inscrire_joueur(TEXT)                 OWNER TO pod_owner;
ALTER ROUTINE rafraichir_classement()               OWNER TO pod_owner;
ALTER ROUTINE fn_appliquer_ordre()                  OWNER TO pod_owner;
ALTER ROUTINE fn_verifier_stops()                   OWNER TO pod_owner;
ALTER ROUTINE fn_declencher_stops()                 OWNER TO pod_owner;

-- 3. SECURITY DEFINER : ces routines s'exécutent avec les droits de pod_owner

ALTER ROUTINE acheter(INT, NUMERIC)          SECURITY DEFINER SET search_path = public;
ALTER ROUTINE vendre(INT, INT)               SECURITY DEFINER SET search_path = public;
ALTER ROUTINE generer_cotations(NUMERIC)     SECURITY DEFINER SET search_path = public;
ALTER ROUTINE rafraichir_classement()        SECURITY DEFINER SET search_path = public;
ALTER ROUTINE inscrire_joueur(TEXT)          SECURITY DEFINER SET search_path = public;
-- bougies additionne les ordres de tous les joueurs 
ALTER ROUTINE bougies(INT, INT, INT)         SECURITY DEFINER SET search_path = public;
-- triggers qui modifient les données d'autres joueurs 
ALTER ROUTINE fn_appliquer_ordre()           SECURITY DEFINER SET search_path = public;
ALTER ROUTINE fn_declencher_stops()          SECURITY DEFINER SET search_path = public;

-- 4. ON RETIRE TOUT À PUBLIC (= tous les rôles du serveur)
-- Par défaut, n'importe qui peut utiliser le schéma public et exécuter les fonctions.
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES  IN SCHEMA public FROM PUBLIC;

GRANT USAGE ON SCHEMA public TO pod_owner, pod_joueur, pod_admin, pod_analyste, pod_moteur, pod_anonyme;

--  DROITS DE CHAQUE RÔLE 

-- Lecture commune à tous les rôles connectés : cours, graphique, fil d'activité, classement
GRANT SELECT ON v_token, v_activite, v_stats_token, mv_classement TO pod_joueur, pod_admin, pod_analyste;
GRANT EXECUTE ON FUNCTION utilisateur_courant(), prix_actuel(INT), bougies(INT, INT, INT)
    TO pod_joueur, pod_admin, pod_analyste;
-- son propre portefeuille 
GRANT SELECT ON portefeuille TO pod_joueur, pod_admin, pod_analyste;

-- JOUEUR
GRANT SELECT (id, pseudo, role, bot) ON utilisateur TO pod_joueur;
GRANT SELECT ON token, cotation, position, ordre, mouvement, v_position TO pod_joueur;

GRANT UPDATE (stop_loss, stop_loss_pct, take_profit, take_profit_pct) ON position TO pod_joueur;
GRANT EXECUTE ON PROCEDURE acheter(INT, NUMERIC), vendre(INT, INT) TO pod_joueur;

-- ADMIN
GRANT SELECT (id, pseudo, role, bot) ON utilisateur TO pod_admin;
GRANT SELECT ON token, cotation, position, ordre, v_position TO pod_admin;
GRANT INSERT ON token, cotation TO pod_admin;
GRANT UPDATE (statut, volatilite) ON token TO pod_admin;
GRANT USAGE ON SEQUENCE token_id_seq, cotation_id_seq TO pod_admin;

-- ANALYSTE : rien de plus que la lecture commune (pas de positions, pas d'écriture)

-- MOTEUR
GRANT SELECT (id, pseudo, role, bot) ON utilisateur TO pod_moteur;
GRANT EXECUTE ON PROCEDURE generer_cotations(NUMERIC), rafraichir_classement() TO pod_moteur;


GRANT SELECT (id, pseudo, role, bot, date_inscription) ON utilisateur TO pod_anonyme;
GRANT EXECUTE ON FUNCTION inscrire_joueur(TEXT) TO pod_anonyme;

-- 6. RLS : chaque ligne n'est visible que par qui y a droit

ALTER TABLE position     ENABLE ROW LEVEL SECURITY;
ALTER TABLE position     FORCE  ROW LEVEL SECURITY;
ALTER TABLE ordre        ENABLE ROW LEVEL SECURITY;
ALTER TABLE ordre        FORCE  ROW LEVEL SECURITY;
ALTER TABLE portefeuille ENABLE ROW LEVEL SECURITY;
ALTER TABLE portefeuille FORCE  ROW LEVEL SECURITY;
ALTER TABLE mouvement    ENABLE ROW LEVEL SECURITY;
ALTER TABLE mouvement    FORCE  ROW LEVEL SECURITY;

-- (rejouable : on supprime les anciennes règles avant de les recréer)
DROP POLICY IF EXISTS position_proprietaire  ON position;
DROP POLICY IF EXISTS position_joueur_lire   ON position;
DROP POLICY IF EXISTS position_joueur_stops  ON position;
DROP POLICY IF EXISTS position_admin_lire    ON position;
DROP POLICY IF EXISTS ordre_proprietaire     ON ordre;
DROP POLICY IF EXISTS ordre_joueur_lire      ON ordre;
DROP POLICY IF EXISTS ordre_admin_lire       ON ordre;
DROP POLICY IF EXISTS portefeuille_proprietaire ON portefeuille;
DROP POLICY IF EXISTS portefeuille_lire      ON portefeuille;
DROP POLICY IF EXISTS mouvement_proprietaire ON mouvement;
DROP POLICY IF EXISTS mouvement_joueur_lire  ON mouvement;


CREATE POLICY position_proprietaire     ON position     TO pod_owner USING (true) WITH CHECK (true);
CREATE POLICY ordre_proprietaire        ON ordre        TO pod_owner USING (true) WITH CHECK (true);
CREATE POLICY portefeuille_proprietaire ON portefeuille TO pod_owner USING (true) WITH CHECK (true);
CREATE POLICY mouvement_proprietaire    ON mouvement    TO pod_owner USING (true) WITH CHECK (true);

-- POSITION
-- USING quelles lignes on peut voir
CREATE POLICY position_joueur_lire ON position FOR SELECT TO pod_joueur
    USING (utilisateur_id = utilisateur_courant());
-- WITH CHECK en gros c'est à quoi la ligne doit ressembler apres la modification
CREATE POLICY position_joueur_stops ON position FOR UPDATE TO pod_joueur
    USING (utilisateur_id = utilisateur_courant() AND statut = 'ouverte')
    WITH CHECK (utilisateur_id = utilisateur_courant());
CREATE POLICY position_admin_lire ON position FOR SELECT TO pod_admin
    USING (true);

-- ORDRE on voit les ordres de ses propres positions
CREATE POLICY ordre_joueur_lire ON ordre FOR SELECT TO pod_joueur
    USING (EXISTS (SELECT 1 FROM position p
                   WHERE p.id = ordre.position_id AND p.utilisateur_id = utilisateur_courant()));
CREATE POLICY ordre_admin_lire ON ordre FOR SELECT TO pod_admin
    USING (true);

-- PORTEFEUILLE uniquement le sien
CREATE POLICY portefeuille_lire ON portefeuille FOR SELECT TO pod_joueur, pod_admin, pod_analyste
    USING (utilisateur_id = utilisateur_courant());

-- MOUVEMENT uniquement ceux de son portefeuille
CREATE POLICY mouvement_joueur_lire ON mouvement FOR SELECT TO pod_joueur
    USING (EXISTS (SELECT 1 FROM portefeuille pf
                   WHERE pf.id = mouvement.portefeuille_id AND pf.utilisateur_id = utilisateur_courant()));
