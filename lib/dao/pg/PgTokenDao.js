import { TokenDao } from '../TokenDao';
import { Token } from '../../models/Token';
import { BusinessError } from '../../erreurs';
import { lignes, ligne } from './outils';

// Les phases (calme / frénésie) n'existent que dans le moteur en mémoire
const versToken = (r) => new Token({ ...r, phase: r.statut === 'mort' ? null : 'normal' });

export class PgTokenDao extends TokenDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  async findAll() {
    return (await lignes(this.db, 'SELECT * FROM v_token ORDER BY id')).map(versToken);
  }

  async findById(id) {
    const r = await ligne(this.db, 'SELECT * FROM v_token WHERE id = $1', [id]);
    return r ? versToken(r) : null;
  }

  // Réservé à l'admin : les autres rôles n'ont pas le droit INSERT (GRANT), PostgreSQL refuse
  async create({ nom, symbole, volatilite, prix }) {
    nom = String(nom || '').trim();
    symbole = String(symbole || '').trim().toUpperCase();
    if (!nom || nom.length > 50) throw new BusinessError('Nom invalide');
    if (!/^[A-Z0-9]{2,10}$/.test(symbole)) throw new BusinessError('Symbole : 2 à 10 lettres/chiffres');
    const { id } = await ligne(
      this.db,
      'INSERT INTO token (nom, symbole, volatilite, prix_initial) VALUES ($1, $2, $3, $4) RETURNING id',
      [nom, symbole, Number(volatilite), Number(prix)]
    );
    // première cotation : le token a tout de suite un prix
    await this.db.query('INSERT INTO cotation (token_id, prix) VALUES ($1, $2)', [id, Number(prix)]);
    return this.findById(id);
  }

  // Réservé à l'admin (droit UPDATE sur les seules colonnes statut et volatilite)
  async update(id, { statut, volatilite }) {
    if (statut !== undefined && !['actif', 'suspendu'].includes(statut)) throw new BusinessError('Statut invalide');
    const r = await ligne(
      this.db,
      `UPDATE token
       SET statut = COALESCE($2, statut), volatilite = COALESCE($3, volatilite)
       WHERE id = $1 AND statut <> 'mort'
       RETURNING id`,
      [id, statut ?? null, volatilite === undefined ? null : Number(volatilite)]
    );
    if (!r) {
      const existe = await ligne(this.db, 'SELECT statut FROM token WHERE id = $1', [id]);
      throw existe ? new BusinessError('Un token mort ne peut plus être modifié') : new BusinessError('Token introuvable', 404);
    }
    return this.findById(id);
  }
}
