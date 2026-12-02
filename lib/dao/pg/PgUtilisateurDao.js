import { UtilisateurDao } from '../UtilisateurDao';
import { Utilisateur } from '../../models/Utilisateur';
import { lignes, ligne } from './outils';

export class PgUtilisateurDao extends UtilisateurDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  async findAll() {
    const rows = await lignes(this.db, 'SELECT id, pseudo, role, bot, date_inscription FROM utilisateur ORDER BY id');
    return rows.map((r) => new Utilisateur(r));
  }

  async findById(id) {
    const r = await ligne(this.db, 'SELECT id, pseudo, role, bot, date_inscription FROM utilisateur WHERE id = $1', [id]);
    return r ? new Utilisateur(r) : null;
  }

  async findBots() {
    const rows = await lignes(this.db, 'SELECT id, pseudo, role, bot FROM utilisateur WHERE bot ORDER BY id');
    return rows.map((r) => new Utilisateur(r));
  }

  // Fonction SQL inscrire_joueur : utilisateur + portefeuille + bonus, ou erreur explicite
  async creerJoueur(pseudo) {
    const { id } = await ligne(this.db, 'SELECT inscrire_joueur($1) AS id', [String(pseudo ?? '')]);
    return this.findById(id);
  }
}
