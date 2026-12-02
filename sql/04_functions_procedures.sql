-- PumpOrDump : fonctions et procédures
-- CREATE OR REPLACE : le script est rejouable.
-- Les erreurs « métier » sont levées avec RAISE EXCEPTION : PostgreSQL annule alors
-- TOUTE la transaction en cours, et l'appli affiche le message au joueur.

-- UTILISATEUR_COURANT : qui est connecté ?
-- L'appli, au début de chaque transaction, fait : SELECT set_config('app.user_id', '12', true);
-- Cette fonction relit cette valeur. Elle servira aussi aux règles RLS (06).
CREATE OR REPLACE FUNCTION utilisateur_courant() RETURNS INT
LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('app.user_id', true), '')::int;
$$;

-- PRIX_ACTUEL : dernier prix connu d'un token (RG2 : c'est le serveur qui fixe le prix)
-- Utilise l'index idx_cotation_token_date : PostgreSQL lit directement la ligne la plus récente.
CREATE OR REPLACE FUNCTION prix_actuel(p_token_id INT) RETURNS NUMERIC
LANGUAGE sql STABLE AS $$
    SELECT prix
    FROM cotation
    WHERE token_id = p_token_id
    ORDER BY horodatage DESC
    LIMIT 1;
$$;

-- EXECUTER_VENTE : vend un pourcentage d'une position au prix actuel
-- Procédure « interne », SANS vérification : elle est appelée par vendre() (après ses
-- contrôles), par le trigger des stop loss / take profit (RG7) et par les rugs (RG8).
-- Elle ne fait qu'insérer l'ordre : c'est le trigger sur ordre (05) qui met à jour
-- la position, le portefeuille et le journal des mouvements.
CREATE OR REPLACE PROCEDURE executer_vente(p_position_id INT, p_pourcentage INT, p_origine TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    v_pos        position%ROWTYPE;
    v_prix       NUMERIC;
    v_quantite   NUMERIC;
    v_cout_vendu NUMERIC;
BEGIN
    SELECT * INTO v_pos FROM position WHERE id = p_position_id;
    v_prix := prix_actuel(v_pos.token_id);

    IF p_pourcentage >= 100 THEN
        -- tout vendre : on prend les valeurs exactes pour retomber pile à 0
        v_quantite   := v_pos.quantite;
        v_cout_vendu := v_pos.cout;
    ELSE
        v_quantite   := v_pos.quantite * p_pourcentage / 100;
        v_cout_vendu := round(v_pos.cout * p_pourcentage / 100, 2);
    END IF;

    INSERT INTO ordre (position_id, sens, quantite, prix, montant, cout_vendu, origine)
    VALUES (p_position_id, 'vente', v_quantite, v_prix, round(v_quantite * v_prix, 2), v_cout_vendu, p_origine);
END;
$$;

-- ACHETER : le joueur connecté achète pour p_montant $ du token p_token_id
-- Appel depuis l'appli : CALL acheter(3, 50);
CREATE OR REPLACE PROCEDURE acheter(p_token_id INT, p_montant NUMERIC)
LANGUAGE plpgsql AS $$
DECLARE
    v_user     INT := utilisateur_courant();
    v_statut   TEXT;
    v_solde    NUMERIC;
    v_prix     NUMERIC;
    v_position INT;
BEGIN
    IF p_montant IS NULL OR p_montant < 1 THEN
        RAISE EXCEPTION 'Montant minimum : 1 $';
    END IF;

    -- RG4 : on ne trade que les tokens actifs
    SELECT statut INTO v_statut FROM token WHERE id = p_token_id;
    IF v_statut IS NULL THEN
        RAISE EXCEPTION 'Token introuvable';
    ELSIF v_statut = 'suspendu' THEN
        RAISE EXCEPTION 'Ce token est suspendu';
    ELSIF v_statut = 'mort' THEN
        RAISE EXCEPTION 'Ce token est mort (rug)';
    END IF;

    -- RG1 : le solde doit couvrir le montant
    -- FOR UPDATE verrouille le portefeuille jusqu'à la fin de la transaction :
    -- deux achats simultanés ne peuvent pas dépenser deux fois le même argent.
    SELECT solde INTO v_solde FROM portefeuille WHERE utilisateur_id = v_user FOR UPDATE;
    IF v_solde IS NULL THEN
        RAISE EXCEPTION 'Seuls les joueurs peuvent trader';
    ELSIF v_solde < p_montant THEN
        RAISE EXCEPTION 'Solde insuffisant (% $ disponibles)', v_solde;
    END IF;

    -- RG2 : prix imposé par le serveur
    v_prix := prix_actuel(p_token_id);

    -- RG5 : on renforce la position ouverte s'il y en a une, sinon on en ouvre une
    SELECT id INTO v_position
    FROM position
    WHERE utilisateur_id = v_user AND token_id = p_token_id AND statut = 'ouverte';

    IF v_position IS NULL THEN
        INSERT INTO position (utilisateur_id, token_id)
        VALUES (v_user, p_token_id)
        RETURNING id INTO v_position;
    END IF;

    -- L'ordre déclenche le trigger qui met à jour position, solde et mouvements (05)
    INSERT INTO ordre (position_id, sens, quantite, prix, montant)
    VALUES (v_position, 'achat', p_montant / v_prix, v_prix, p_montant);
END;
$$;

-- VENDRE : le joueur connecté vend p_pourcentage % de sa position
-- Appel depuis l'appli : CALL vendre(42, 50);
CREATE OR REPLACE PROCEDURE vendre(p_position_id INT, p_pourcentage INT)
LANGUAGE plpgsql AS $$
DECLARE
    v_pos    position%ROWTYPE;
    v_statut TEXT;
BEGIN
    -- FOR UPDATE : personne d'autre (ex. un stop loss) ne peut toucher la position en même temps
    SELECT * INTO v_pos FROM position WHERE id = p_position_id FOR UPDATE;

    -- la position d'un autre joueur est traitée comme introuvable
    IF v_pos.id IS NULL OR v_pos.utilisateur_id IS DISTINCT FROM utilisateur_courant() THEN
        RAISE EXCEPTION 'Position introuvable';
    ELSIF v_pos.statut = 'fermee' THEN
        RAISE EXCEPTION 'Position déjà fermée';
    ELSIF p_pourcentage IS NULL OR p_pourcentage NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Pourcentage entre 1 et 100';
    END IF;

    -- RG4
    SELECT statut INTO v_statut FROM token WHERE id = v_pos.token_id;
    IF v_statut <> 'actif' THEN
        RAISE EXCEPTION 'Ce token n''est pas actif (%)', v_statut;
    END IF;

    CALL executer_vente(p_position_id, p_pourcentage, 'manuel');
END;
$$;

-- GENERER_COTATIONS : une seconde de marché (appelée chaque seconde par le moteur)
--   1. RG8 : chaque token actif de plus de 2 minutes a une petite chance de se faire « rug » :
--      son prix chute d'environ 90 %, les positions encore ouvertes sont liquidées, il meurt ;
--   2. sinon, son prix fait un petit pas au hasard (même formule que 02_data) ;
--   3. RG9 : s'il reste moins de 5 tokens vivants, de nouveaux tokens naissent (et parfois
--      un de plus, jusqu'à 8).
-- p_proba_rug : chance de rug par seconde. 0,011 % par défaut (environ 1 token sur 3
-- se fait rug dans l'heure) ; CALL generer_cotations(1) force un rug (tests, démo).
-- Chaque INSERT dans cotation déclenche le trigger des stop loss / take profit (RG7).
CREATE OR REPLACE PROCEDURE generer_cotations(p_proba_rug NUMERIC DEFAULT 0.00011)
LANGUAGE plpgsql AS $$
DECLARE
    v_token RECORD;
    v_pos   RECORD;
    v_prix  NUMERIC;
BEGIN
    FOR v_token IN SELECT * FROM token WHERE statut = 'actif' LOOP
        v_prix := prix_actuel(v_token.id);

        IF v_token.date_creation < now() - interval '2 minutes' AND random() < p_proba_rug THEN
            -- RG8 : chute de -87 % à -93 %
            INSERT INTO cotation (token_id, prix, volume)
            VALUES (v_token.id, greatest(v_prix * (0.07 + random() * 0.06), 0.00000001), round((500 + random() * 500)::numeric, 2));

            -- liquidation de toutes les positions encore ouvertes sur ce token
            FOR v_pos IN SELECT id FROM position WHERE token_id = v_token.id AND statut = 'ouverte' LOOP
                CALL executer_vente(v_pos.id, 100, 'rug');
            END LOOP;

            UPDATE token SET statut = 'mort', date_mort = now() WHERE id = v_token.id;
        ELSE
            INSERT INTO cotation (token_id, prix, volume)
            VALUES (v_token.id,
                    greatest(v_prix * exp(v_token.volatilite * random_normal()), 0.00000001),
                    round((random() * 80)::numeric, 2));
        END IF;
    END LOOP;

    -- RG9 : toujours au moins 5 tokens vivants
    WHILE (SELECT count(*) FROM token WHERE statut <> 'mort') < 5 LOOP
        CALL creer_token();
    END LOOP;
    -- ... et jusqu'à 8, une naissance spontanée de temps en temps (en moyenne toutes les 10 min)
    IF (SELECT count(*) FROM token WHERE statut <> 'mort') < 8 AND random() < 1.0 / 600 THEN
        CALL creer_token();
    END IF;
END;
$$;

-- CREER_TOKEN : naissance d'un token au nom, symbole, volatilité et prix aléatoires
CREATE OR REPLACE PROCEDURE creer_token()
LANGUAGE plpgsql AS $$
DECLARE
    -- un mot de chaque liste, tiré au hasard
    v_mot1 TEXT := (ARRAY['Moon', 'Turbo', 'Pepe', 'Shiba', 'Rocket', 'Giga'])[1 + floor(random() * 6)::int];
    v_mot2 TEXT := (ARRAY['Doge', 'Frog', 'Cat', 'Inu', 'Coin', 'Laser'])[1 + floor(random() * 6)::int];
    v_id   INT  := nextval('token_id_seq');   -- on réserve l'id pour l'utiliser dans le symbole
BEGIN
    INSERT INTO token (id, nom, symbole, volatilite, prix_initial)
    VALUES (
        v_id,
        v_mot1 || ' ' || v_mot2,                               -- ex. « Turbo Frog »
        upper(left(v_mot1, 2) || left(v_mot2, 2)) || v_id,     -- ex. TUFR7 (l'id le rend unique)
        round((0.008 + random() * 0.032)::numeric, 4),         -- volatilité entre 0,8 % et 4 %
        round(power(10, -3 + random() * 6.5)::numeric, 8)      -- prix de 0,001 à ~3 000 $
    );

    -- un premier prix, pour que prix_actuel() fonctionne tout de suite
    INSERT INTO cotation (token_id, prix) SELECT v_id, prix_initial FROM token WHERE id = v_id;
END;
$$;

-- BOUGIES : la requête complexe du projet
-- Regroupe les cotations d'un token en « bougies » de p_intervalle secondes, pour le graphique :
--   ouverture (premier prix), haut (max), bas (min), clôture (dernier prix), volume.
-- Le volume additionne celui du marché simulé ET les ordres des joueurs.
-- Techniques : CTE (WITH), date_bin + GROUP BY, agrégats ordonnés, jointure externe, sous-requête.
CREATE OR REPLACE FUNCTION bougies(p_token_id INT, p_intervalle INT, p_limite INT DEFAULT 300)
RETURNS TABLE (debut TIMESTAMPTZ, ouverture NUMERIC, haut NUMERIC, bas NUMERIC, cloture NUMERIC, volume NUMERIC)
LANGUAGE sql STABLE AS $$
    WITH prix_par_bougie AS (
        -- date_bin range chaque cotation dans sa tranche de p_intervalle secondes
        SELECT date_bin(make_interval(secs => p_intervalle), horodatage, TIMESTAMPTZ '2000-01-01') AS debut,
               (array_agg(prix ORDER BY horodatage))[1]      AS ouverture,
               MAX(prix)                                     AS haut,
               MIN(prix)                                     AS bas,
               (array_agg(prix ORDER BY horodatage DESC))[1] AS cloture,
               SUM(volume)                                   AS volume_marche
        FROM cotation
        WHERE token_id = p_token_id
        GROUP BY 1
    ),
    volume_joueurs AS (
        -- même découpage pour les ordres passés sur ce token
        SELECT date_bin(make_interval(secs => p_intervalle), o.horodatage, TIMESTAMPTZ '2000-01-01') AS debut,
               SUM(o.montant) AS volume_ordres
        FROM ordre o
        JOIN position p ON p.id = o.position_id
        WHERE p.token_id = p_token_id
        GROUP BY 1
    )
    SELECT *
    FROM (
        -- les p_limite bougies les plus récentes...
        SELECT b.debut, b.ouverture, b.haut, b.bas, b.cloture,
               b.volume_marche + COALESCE(v.volume_ordres, 0) AS volume
        FROM prix_par_bougie b
        LEFT JOIN volume_joueurs v ON v.debut = b.debut
        ORDER BY b.debut DESC
        LIMIT p_limite
    ) dernieres
    ORDER BY debut;   -- ...remises dans l'ordre chronologique pour le graphique
$$;

-- INSCRIRE_JOUEUR : création d'un compte joueur depuis l'écran de connexion
-- Crée l'utilisateur, son portefeuille et le bonus de bienvenue de 1 000 $ (tout ou rien).
-- C'est une fonction (et pas une procédure) car elle RENVOIE l'id du nouveau joueur.
CREATE OR REPLACE FUNCTION inscrire_joueur(p_pseudo TEXT) RETURNS INT
LANGUAGE plpgsql AS $$
DECLARE
    v_id           INT;
    v_portefeuille INT;
BEGIN
    p_pseudo := trim(p_pseudo);
    IF p_pseudo IS NULL OR p_pseudo !~ '^[A-Za-z0-9_]{3,20}$' THEN
        RAISE EXCEPTION 'Pseudo : 3 à 20 caractères (lettres, chiffres, _)';
    ELSIF lower(p_pseudo) IN ('admin', 'analyste', 'administrateur', 'moderateur', 'system') THEN
        RAISE EXCEPTION 'Ce pseudo est déjà pris';
    ELSIF (SELECT count(*) FROM utilisateur) >= 500 THEN
        RAISE EXCEPTION 'La partie est pleine';
    END IF;

    INSERT INTO utilisateur (pseudo) VALUES (p_pseudo) RETURNING id INTO v_id;
    INSERT INTO portefeuille (utilisateur_id, solde) VALUES (v_id, 1000) RETURNING id INTO v_portefeuille;
    INSERT INTO mouvement (portefeuille_id, montant, type) VALUES (v_portefeuille, 1000, 'bonus');
    RETURN v_id;
EXCEPTION
    -- l'index unique sur lower(pseudo) a refusé : on traduit l'erreur pour le joueur
    WHEN unique_violation THEN
        RAISE EXCEPTION 'Ce pseudo est déjà pris';
END;
$$;

-- RAFRAICHIR_CLASSEMENT : recalcule la vue matérialisée (appelée toutes les 10 s par le moteur)
-- Seul le propriétaire d'une vue matérialisée peut la rafraîchir : cette procédure sera
-- SECURITY DEFINER (06), le moteur aura juste le droit de l'appeler.
CREATE OR REPLACE PROCEDURE rafraichir_classement()
LANGUAGE sql AS $$
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_classement;
$$;
