-- PumpOrDump : triggers
-- Un trigger = une fonction que PostgreSQL lance TOUT SEUL quand une table change.
-- Rejouable : CREATE OR REPLACE pour les fonctions, DROP TRIGGER IF EXISTS avant CREATE TRIGGER.

-- 1. APRÈS chaque ordre : mettre à jour la position, le solde et le journal (RG3 + RG1)
-- AFTER  : l'ordre doit d'abord exister, car le mouvement fait référence à son id (clé étrangère).
-- ROW    : chaque ordre a ses propres conséquences (sa position, son montant).
CREATE OR REPLACE FUNCTION fn_appliquer_ordre() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_utilisateur  INT;
    v_portefeuille INT;
    v_montant      NUMERIC;   -- négatif pour un achat (débit), positif pour une vente (crédit)
BEGIN
    IF NEW.sens = 'achat' THEN
        -- RG3 : la position gagne les tokens et leur coût
        UPDATE position
        SET quantite = quantite + NEW.quantite,
            cout     = cout + NEW.montant
        WHERE id = NEW.position_id
        RETURNING utilisateur_id INTO v_utilisateur;

        v_montant := -NEW.montant;
    ELSE
        -- RG3 : la position perd les tokens vendus et leur coût
        UPDATE position
        SET quantite = quantite - NEW.quantite,
            cout     = cout - NEW.cout_vendu
        WHERE id = NEW.position_id
        RETURNING utilisateur_id INTO v_utilisateur;

        -- plus aucun token : la position est fermée, ses stops disparaissent
        UPDATE position
        SET statut = 'fermee', date_fermeture = now(), cout = 0,
            stop_loss = NULL, stop_loss_pct = NULL, take_profit = NULL, take_profit_pct = NULL
        WHERE id = NEW.position_id AND quantite = 0;

        v_montant := NEW.montant;
    END IF;

    -- RG1 : le portefeuille est débité / crédité.
    -- Si le solde passait sous 0, le CHECK (solde >= 0) ferait tout échouer.
    UPDATE portefeuille
    SET solde = solde + v_montant
    WHERE utilisateur_id = v_utilisateur
    RETURNING id INTO v_portefeuille;

    -- Journal : une ligne par mouvement d'argent (une vente à 0 $ n'en crée pas)
    IF v_montant <> 0 THEN
        INSERT INTO mouvement (portefeuille_id, ordre_id, montant, type)
        VALUES (v_portefeuille, NEW.id, v_montant, NEW.sens);
    END IF;

    RETURN NULL;   -- valeur ignorée pour un trigger AFTER
END;
$$;

DROP TRIGGER IF EXISTS trg_appliquer_ordre ON ordre;
CREATE TRIGGER trg_appliquer_ordre
AFTER INSERT ON ordre
FOR EACH ROW EXECUTE FUNCTION fn_appliquer_ordre();

-- 2. AVANT de modifier les stops d'une position : vérifier qu'ils ont un sens (RG6)
-- BEFORE : on refuse la modification avant qu'elle soit écrite.
-- ROW    : chaque position est comparée au prix actuel de SON token.
-- On ne vérifie qu'une valeur qui CHANGE (le trigger 1 et le trigger 3 retirent des stops).
CREATE OR REPLACE FUNCTION fn_verifier_stops() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_prix NUMERIC := prix_actuel(NEW.token_id);
BEGIN
    IF NEW.stop_loss IS DISTINCT FROM OLD.stop_loss AND NEW.stop_loss >= v_prix THEN
        RAISE EXCEPTION 'Le stop loss doit être sous le prix actuel (%)', v_prix;
    END IF;

    IF NEW.take_profit IS DISTINCT FROM OLD.take_profit AND NEW.take_profit <= v_prix THEN
        RAISE EXCEPTION 'Le take profit doit être au-dessus du prix actuel (%)', v_prix;
    END IF;

    RETURN NEW;    -- pour un trigger BEFORE : la ligne qui sera réellement écrite
END;
$$;

DROP TRIGGER IF EXISTS trg_verifier_stops ON position;
CREATE TRIGGER trg_verifier_stops
BEFORE UPDATE OF stop_loss, take_profit ON position
FOR EACH ROW EXECUTE FUNCTION fn_verifier_stops();

-- 3. APRÈS chaque nouvelle cotation : déclencher les stop loss / take profit touchés (RG7)
-- AFTER : le nouveau prix doit être enregistré, c'est à ce prix que la vente se fait.
-- ROW   : chaque nouveau prix est comparé aux stops des positions de son token.
CREATE OR REPLACE FUNCTION fn_declencher_stops() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_pos RECORD;
BEGIN
    -- Stop loss touché : le prix est descendu jusqu'au stop
    FOR v_pos IN
        SELECT id, stop_loss_pct FROM position
        WHERE token_id = NEW.token_id AND statut = 'ouverte' AND NEW.prix <= stop_loss
    LOOP
        CALL executer_vente(v_pos.id, v_pos.stop_loss_pct, 'stop_loss');
        -- s'il reste des tokens, ce stop est « consommé » pour ne pas se redéclencher
        UPDATE position SET stop_loss = NULL, stop_loss_pct = NULL
        WHERE id = v_pos.id AND statut = 'ouverte';
    END LOOP;

    -- Take profit touché : le prix est monté jusqu'à l'objectif
    FOR v_pos IN
        SELECT id, take_profit_pct FROM position
        WHERE token_id = NEW.token_id AND statut = 'ouverte' AND NEW.prix >= take_profit
    LOOP
        CALL executer_vente(v_pos.id, v_pos.take_profit_pct, 'take_profit');
        UPDATE position SET take_profit = NULL, take_profit_pct = NULL
        WHERE id = v_pos.id AND statut = 'ouverte';
    END LOOP;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_declencher_stops ON cotation;
CREATE TRIGGER trg_declencher_stops
AFTER INSERT ON cotation
FOR EACH ROW EXECUTE FUNCTION fn_declencher_stops();
