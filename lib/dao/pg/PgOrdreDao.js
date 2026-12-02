import { OrdreDao } from '../OrdreDao';
import { Activite } from '../../models/Ordre';
import { BusinessError } from '../../erreurs';
import { lignes, positionsAvecOrdres } from './outils';

export class PgOrdreDao extends OrdreDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  // CALL acheter : la procédure vérifie RG1, RG2, RG4, RG5 ; les triggers font le reste
  async acheter(tokenId, montant) {
    montant = Math.round(Number(montant) * 100) / 100;
    if (!Number.isFinite(montant)) throw new BusinessError('Montant invalide');
    await this.db.query('CALL acheter($1, $2)', [tokenId, montant]);
    return (await positionsAvecOrdres(this.db, "token_id = $1 AND statut = 'ouverte'", [tokenId]))[0];
  }

  async vendre(positionId, pourcentage) {
    pourcentage = Number(pourcentage);
    if (!Number.isInteger(pourcentage)) throw new BusinessError('Pourcentage entre 1 et 100');
    await this.db.query('CALL vendre($1, $2)', [positionId, pourcentage]);
    return (await positionsAvecOrdres(this.db, 'id = $1', [positionId]))[0];
  }

  // Vue v_activite : publique (sans security_invoker), colonnes non sensibles
  async activiteRecente(limite = 25) {
    const rows = await lignes(this.db, 'SELECT * FROM v_activite ORDER BY horodatage DESC, id DESC LIMIT $1', [limite]);
    return rows.map((r) => new Activite(r));
  }

  // Trades des AUTRES joueurs sur un token (points sur le graphique)
  async ordresDesAutres(tokenId, depuis) {
    return lignes(
      this.db,
      `SELECT id, horodatage, prix, sens, montant, pseudo
       FROM v_activite
       WHERE token_id = $1
         AND horodatage >= to_timestamp($2 / 1000.0)
         AND utilisateur_id IS DISTINCT FROM utilisateur_courant()
       ORDER BY horodatage`,
      [tokenId, depuis]
    );
  }
}
