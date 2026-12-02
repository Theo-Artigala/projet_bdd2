// Connexion à PostgreSQL et transaction par requête HTTP.
// L'appli se connecte TOUJOURS avec le compte pod_app (jamais en superutilisateur ni en
// propriétaire). À chaque requête, elle « devient » le rôle de l'utilisateur connecté et
// indique son id : c'est ce qui permet à la RLS de filtrer les lignes.
import pg from 'pg';
import { BusinessError } from '../../erreurs';

// Conversion des types PostgreSQL vers JavaScript :
//   NUMERIC et BIGINT (COUNT) arrivent en texte par défaut → nombres ;
//   TIMESTAMPTZ → nombre de millisecondes (comme Date.now(), ce qu'attend l'interface).
pg.types.setTypeParser(1700, (v) => parseFloat(v));            // NUMERIC
pg.types.setTypeParser(20, (v) => parseInt(v, 10));             // BIGINT
// PostgreSQL écrit « 2026-12-02 15:46:00.12+01 » : on le met au format ISO puis en millisecondes
pg.types.setTypeParser(1184, (v) => Date.parse(v.replace(' ', 'T').replace(/([+-]\d\d)$/, '$1:00')));

const URL_PAR_DEFAUT = 'postgres://pod_app:pod_app@localhost:5432/pumpordump';

function pool() {
  if (!globalThis.__pod_pool) {
    globalThis.__pod_pool = new pg.Pool({ connectionString: process.env.DATABASE_URL || URL_PAR_DEFAUT, max: 10 });
  }
  return globalThis.__pod_pool;
}

// Rôle PostgreSQL de chaque rôle applicatif
const ROLES = {
  joueur: 'pod_joueur',
  admin: 'pod_admin',
  analyste: 'pod_analyste',
  moteur: 'pod_moteur',
  anonyme: 'pod_anonyme',
};

/**
 * Ouvre une transaction au nom de l'utilisateur, exécute fn(client), puis valide.
 * En cas d'erreur : ROLLBACK (rien n'est enregistré) et l'erreur est traduite.
 */
export async function enTransaction(ctx, fn) {
  const role = ROLES[ctx.role];
  if (!role) throw new BusinessError('Rôle inconnu', 403);
  const client = await pool().connect();
  try {
    await client.query('BEGIN');
    // équivalent de SET LOCAL ROLE pod_xxx, mais avec une requête paramétrée
    await client.query("SELECT set_config('role', $1, true)", [role]);
    // l'id de l'utilisateur connecté, relu par utilisateur_courant() (procédures et RLS)
    await client.query("SELECT set_config('app.user_id', $1, true)", [String(ctx.utilisateurId ?? '')]);
    const resultat = await fn(client);
    await client.query('COMMIT');
    return resultat;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw traduireErreur(e);
  } finally {
    client.release();
  }
}

// Messages lisibles pour les contraintes UNIQUE
const CONTRAINTES = {
  token_symbole_key: 'Symbole déjà utilisé',
  uq_utilisateur_pseudo: 'Ce pseudo est déjà pris',
  uq_position_ouverte: 'Une position est déjà ouverte sur ce token',
};

// Transforme une erreur PostgreSQL en BusinessError, affichée proprement au joueur
export function traduireErreur(e) {
  if (e instanceof BusinessError || !e?.code) return e;
  switch (e.code) {
    case 'P0001': { // RAISE EXCEPTION d'une procédure ou d'un trigger : on garde son message
      const statut = /introuvable/i.test(e.message) ? 404 : /déjà pris/i.test(e.message) ? 409 : 400;
      return new BusinessError(e.message, statut);
    }
    case '42501': return new BusinessError('Accès refusé', 403);          // droit manquant (GRANT)
    case '23505': return new BusinessError(CONTRAINTES[e.constraint] || 'Valeur déjà utilisée', 409);
    case '23514': return new BusinessError('Valeur refusée par les règles de la base', 400); // CHECK
    case '22P02':                                                          // texte non numérique...
    case '22003': return new BusinessError('Valeur invalide', 400);        // nombre hors limites
    default: return e;
  }
}
